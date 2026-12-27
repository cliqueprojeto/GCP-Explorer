import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// Painéis de correção de retrato, remoção, céu, cor e olhos vermelhos.

struct RetouchPanel: View {
    @ObservedObject var session: EditorSession
    @State private var amount = 60.0
    @State private var eye = "#3d7fd9"
    @State private var lip = "#e0567f"
    @State private var hair = "#5a3825"
    @Environment(\.palette) private var palette
    private static let eyes: [(String, String)] = [("Azul", "#3d7fd9"), ("Verde", "#3f9a52"), ("Mel", "#b07a2a"), ("Castanho", "#5b3a1e"), ("Cinza", "#8a96a3"), ("Violeta", "#8e5bd6")]
    private static let lips: [(String, String)] = [("Rosa", "#e0567f"), ("Vermelho", "#c41e3a"), ("Vinho", "#6d1a36"), ("Coral", "#ff6f5e"), ("Nude", "#c98b7a")]
    private static let hairs: [(String, String)] = [("Preto", "#1b1612"), ("Castanho", "#5a3825"), ("Loiro", "#d9b36c"), ("Ruivo", "#a6421c"), ("Platinado", "#e8e4da"), ("Rosa", "#e98ab0"), ("Azul", "#3a6fd8")]
    var body: some View {
        PanelHeader("Correções", "Retrato e reparos. Cada correção entra na lista abaixo e pode ser desligada.")
        AdjustSlider("Intensidade", value: $amount, range: 5...100, neutral: 60)
        CompareButton(session: session)
        ForEach(RetouchKind.sections, id: \.name) { s in
            PanelSection(s.name) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
                    ForEach(s.kinds) { k in Button { run(k) } label: { Text(L(k.text.name)).frame(maxWidth: .infinity) }.buttonStyle(.gcp).accessibilityHint(Text(L(k.text.hint))) }
                }
                if s.kinds.contains(.eye_color) { Swatches(title: "Cor dos olhos:", colors: Self.eyes, value: $eye) }
                if s.kinds.contains(.lips) { Swatches(title: "Cor dos lábios:", colors: Self.lips, value: $lip) }
                if s.kinds.contains(.hair) { Swatches(title: "Cor do cabelo:", colors: Self.hairs, value: $hair) }
            }
        }
        PanelSection("À mão") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                ForEach(RetouchBrush.allCases) { b in
                    let on = session.mode == .retouch && session.retouchBrush == b
                    PanelToggle(b.text.name, on: on) { session.retouchBrush = b; session.mode = on ? .view : .retouch }
                }
            }
            if session.mode == .retouch {
                Text(L(session.retouchBrush.text.hint)).font(.footnote).foregroundStyle(palette.accent)
                BrushSliders(session: session)
                AdjustSlider("Força do pincel", value: $session.retouchStrength, range: 5...100, neutral: 60)
            }
        }
        PanelSection("Olhos vermelhos") {
            Button("Corrigir automaticamente", systemImage: "eye") {
                session.pixelEdit("Olhos vermelhos", empty: "Não achei olhos vermelhos. Clique sobre cada olho para corrigir.") { img, _ in
                    var n = 0; for b in Retouch.findRedEyes(img) { n += Retouch.fixRedEye(&img, b) }; return n > 0
                }
            }.buttonStyle(.gcp)
            PanelToggle("Tocar em cada olho", icon: "hand.tap", on: session.mode == .redEye) { session.mode = session.mode == .redEye ? .view : .redEye }
            if session.mode == .redEye { AdjustSlider("Tamanho do clique", value: Binding { session.redEyeSize * 100 } set: { session.redEyeSize = $0 / 100 }, range: 1...20, neutral: 5) }
        }
        RecolorPanel(session: session)
        EditsList(session: session)
    }
    private func run(_ k: RetouchKind) {
        let a = amount / 100, c = k == .eye_color ? eye : k == .lips ? lip : k == .hair ? hair : nil
        session.pixelEdit(k.text.name, empty: k == .hair ? "Não achei cabelo nesta foto." : k == .slim || k == .widen ? "Não achei pessoas nesta foto." : "Não achei rosto nesta foto.") { img, cg in
            var f = PhotoVision.faces(cg, pixels: img)
            if f.faces.isEmpty, ![.slim, .widen, .hair].contains(k), !k.rawValue.hasPrefix("tone_"), let g = PhotoVision.guessFace(img, space: PhotoRenderer.space(cg)) { f.faces = [g] }
            let h = k == .hair ? PhotoVision.hair(cg, pixels: img, faces: f.faces) : nil
            return Retouch.apply(k, &img, faces: f.faces, people: f.people, hairMask: h, amount: a, color: c)
        }
    }
}

struct Swatches: View {
    let title: String, colors: [(String, String)]
    @Binding var value: String
    @Environment(\.palette) private var palette
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L(title)).font(.footnote)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(colors, id: \.1) { n, c in
                        Button { value = c } label: { Circle().fill(Color(css: c)).frame(width: 30, height: 30).overlay(Circle().stroke(value == c ? palette.accent : palette.text.opacity(0.2), lineWidth: value == c ? 3 : 1)).frame(width: 40, height: 40) }
                            .buttonStyle(.plain).accessibilityLabel(Text(L(n))).accessibilityAddTraits(value == c ? .isSelected : [])
                    }
                    ColorPicker("Outra cor", selection: Binding { Color(css: value) } set: { value = $0.css }, supportsOpacity: false).labelsHidden().frame(width: 44, height: 44)
                }
            }
        }
    }
}

struct RecolorPanel: View {
    @ObservedObject var session: EditorSession
    @State private var to = "#8e44ff"
    @State private var range = 36.0
    @State private var strength = 100.0
    private static let list: [(String, String)] = [("Vermelho", "#e02424"), ("Laranja", "#ff8a00"), ("Amarelo", "#ffd400"), ("Verde", "#2ecc40"), ("Ciano", "#00c8d6"), ("Azul", "#2f6bff"), ("Roxo", "#8e44ff"), ("Rosa", "#ff4fa3")]
    var body: some View {
        PanelSection("Trocar cor") {
            Text("Muda uma cor da foto por outra, mantendo luz e textura (ex.: aurora verde → roxa).").font(.footnote)
            HStack {
                PanelToggle("Escolher na foto", icon: "eyedropper", on: session.mode == .pick(.recolor)) { session.mode = session.mode == .pick(.recolor) ? .view : .pick(.recolor) }
                if let c = session.recolorFrom { RoundedRectangle(cornerRadius: 6).fill(Color(css: c)).frame(width: 40, height: 40).accessibilityLabel(Text("Cor atual")); Button("Automático") { session.recolorFrom = nil }.buttonStyle(.gcp) } else { Text("Automático").font(.footnote) }
            }
            Swatches(title: "Nova cor", colors: Self.list, value: $to)
            AdjustSlider("Alcance dos tons", value: $range, range: 6...90, neutral: 36)
            AdjustSlider("Intensidade", value: $strength, range: 5...100, neutral: 100)
            Button("Trocar cor") {
                let from = session.recolorFrom, t = to, r = Float(range)
                session.pixelEdit("Trocar cor", empty: "Não achei essa cor na foto.", amount: strength / 100) { img, _ in
                    guard let a = from.flatMap(Retouch.tone) ?? Retouch.dominant(img), let b = Retouch.tone(t) else { return false }
                    return Retouch.recolor(&img, from: a, to: b, tolerance: r, strength: 1) > 0
                }
            }.buttonStyle(.gcpPrimary)
        }
    }
}

/// Remoções, retoques e recortes feitos, com liga/desliga.
struct EditsList: View {
    @ObservedObject var session: EditorSession
    @State private var backdrop: PhotosPickerItem?
    var body: some View {
        if !session.s.edits.isEmpty {
            PanelSection("Edições feitas") {
                ForEach(session.s.edits.reversed()) { e in
                    HStack {
                        Text(L(e.name)).font(.subheadline); Spacer()
                        Button { change(e.id) { $0.on.toggle() } } label: { Image(systemName: e.on ? "eye" : "eye.slash").frame(width: 40, height: 40) }.accessibilityLabel(Text("Mostrar ou ocultar o efeito"))
                        Button(role: .destructive) { session.edit { $0.edits.removeAll { $0.id == e.id } } } label: { Image(systemName: "trash").frame(width: 40, height: 40) }.accessibilityLabel(Text("Excluir"))
                    }.buttonStyle(.borderless)
                    AdjustSlider("Intensidade", value: Binding { (session.s.edits.first { $0.id == e.id }?.amount ?? 1) * 100 } set: { v in if let i = session.s.edits.firstIndex(where: { $0.id == e.id }) { session.doc.state.develop.edits[i].amount = v / 100 } }, range: 0...100, neutral: 100) { session.gesture($0) }
                    if e.kind == .alpha { fund(e) }
                }
            }
        }
    }
    private func change(_ id: UUID, _ f: (inout PixelEdit) -> Void) { session.edit { d in if let i = d.edits.firstIndex(where: { $0.id == id }) { f(&d.edits[i]) } } }
    @ViewBuilder private func fund(_ e: PixelEdit) -> some View {
        ChoiceChips(options: [(PixelEdit.Backdrop.transparent, "Transparente"), (.color, "Cor"), (.blur, "Desfocado"), (.gradient, "Degradê")] + (e.image == nil ? [] : [(.image, "Imagem")]), selection: Binding { e.backdrop } set: { v in change(e.id) { $0.backdrop = v } })
        if e.backdrop == .color || e.backdrop == .gradient { ColorPicker("Cor do fundo", selection: Binding { Color(css: e.color) } set: { c in change(e.id) { $0.color = c.css } }, supportsOpacity: false) }
        PhotosPicker("Usar uma foto minha", selection: $backdrop, matching: .images).buttonStyle(.gcp)
            .onChange(of: backdrop) { _, v in
                guard let v else { return }
                backdrop = nil
                Busy.shared.run("Abrindo a foto…") {
                    guard let c = try await PickedPhoto.load(v) else { throw MediaFailure.noImage }
                    let n = try await PhotoRenderer.work { try PhotoRasters.save(c) }
                    change(e.id) { $0.image = n; $0.backdrop = .image }
                }
            }
    }
}
enum PickedPhoto {
    /// Foto da fototeca já de pé, com até 4096 px.
    static func load(_ p: PhotosPickerItem) async throws -> CGImage? {
        guard let d = try await p.loadTransferable(type: Data.self) else { return nil }
        return try await PhotoRenderer.work { decode(CGImageSourceCreateWithData(d as CFData, nil)) }
    }
    static func decode(_ s: CGImageSource?) -> CGImage? {
        s.flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 4096] as CFDictionary) }
    }
}

// MARK: Remover

struct RemovePanel: View {
    @ObservedObject var session: EditorSession
    @AppStorage("removeStrength") private var strength = 100.0
    @State private var keyTolerance = 25.0
    @State private var keySoft = 30.0
    @State private var linked = true
    @State private var despill = true
    @State private var invert = false
    @State private var paper = 50.0
    @State private var paperSoft = 35.0
    @State private var ink = 30.0
    @Environment(\.palette) private var palette
    var body: some View {
        PanelHeader("Remover", "Apague objetos e pessoas ou recorte o fundo, neste aparelho.")
        PanelSection("Remover objeto") {
            if session.mode != .select {
                Button("Selecionar na foto", systemImage: "hand.tap") { start() }.buttonStyle(.gcpPrimary)
            } else {
                ChoiceChips(options: [(CanvasMode.Select.tap, "Tocar"), (.wand, "Varinha"), (.brush, "Pincel"), (.box, "Caixa")], selection: $session.selectTool)
                Text(L(hint)).font(.footnote).foregroundStyle(palette.accent)
                ChoiceChips(options: [(false, "Marcar"), (true, "Desmarcar")], selection: $session.erasing)
                if session.selectTool == .wand || session.selectTool == .tap {
                    AdjustSlider("Tolerância", value: $session.tolerance, range: 1...100, neutral: 32)
                    Toggle("Só a área ligada ao clique", isOn: $session.contiguous)
                }
                if session.selectTool == .brush { BrushSliders(session: session) }
                Button("Detectar elementos", systemImage: "viewfinder") { session.detect() }.buttonStyle(.gcp)
                if !session.elements.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) { ForEach(session.elements) { e in PanelToggle(e.label, on: session.picked.contains(e.id)) { session.toggle(e) } } }
                }
                HStack { Button("Limpar") { session.clearSelection() }.buttonStyle(.gcp); Button("Inverter") { session.invertSelection() }.buttonStyle(.gcp); Button("Concluir") { session.clearSelection(); session.mode = .view }.buttonStyle(.gcp) }
                AdjustSlider("Intensidade da remoção", value: $strength, range: 5...100, neutral: 100)
                Button { session.removeSelection(strength: strength) } label: { Label("Remover e preencher", systemImage: "eraser").frame(maxWidth: .infinity) }.buttonStyle(.gcpPrimary).disabled(session.selection == nil)
                Button("Recortar objeto", systemImage: "scissors") { keep() }.buttonStyle(.gcp).disabled(session.selection == nil)
            }
        }
        PanelSection("Remover pessoas") {
            Text("Apaga pessoas e reconstrói o cenário").font(.footnote)
            Button("Remover pessoas", systemImage: "person.2.slash") { session.fill("Remover pessoas", strength) { _, cg in PhotoVision.people(cg, instances: false).first } }.buttonStyle(.gcp)
        }
        PanelSection("Remover fundo") {
            Button { subject(false) } label: { Label("Remover fundo", systemImage: "person.crop.rectangle").frame(maxWidth: .infinity) }.buttonStyle(.gcp)
            Button { subject(true) } label: { Label("Remover o assunto", systemImage: "rectangle.dashed").frame(maxWidth: .infinity) }.buttonStyle(.gcp)
            if let e = session.s.edits.last(where: { $0.kind == .alpha }), e.on { Text("Escolha o novo fundo em Edições feitas, abaixo.").font(.footnote).foregroundStyle(palette.dim) }
        }
        PanelSection("Remover cor", open: false) {
            HStack {
                PanelToggle("Escolher na foto", icon: "eyedropper", on: session.mode == .pick(.colorKey)) { session.mode = session.mode == .pick(.colorKey) ? .view : .pick(.colorKey) }
                if let c = session.keyColor { RoundedRectangle(cornerRadius: 6).fill(Color(css: c)).frame(width: 40, height: 40).accessibilityLabel(Text("Cor escolhida")) } else { Text("Nenhuma cor escolhida ainda.").font(.footnote) }
            }
            AdjustSlider("Tolerância", value: $keyTolerance, range: 1...100, neutral: 25); AdjustSlider("Suavidade da borda", value: $keySoft, range: 0...100, neutral: 30)
            Toggle("Só a área ligada ao clique", isOn: $linked); Toggle("Limpar o reflexo da cor", isOn: $despill); Toggle("Inverter (manter só a cor)", isOn: $invert)
            Button("Aplicar remoção") { key() }.buttonStyle(.gcpPrimary).disabled(session.keyColor == nil)
        }
        PanelSection("Fundo de assinatura", open: false) {
            Text("Ajuste até sobrar só a tinta. O papel vira transparência.").font(.footnote)
            AdjustSlider("Limite do papel", value: $paper, range: 0...100, neutral: 50); AdjustSlider("Suavidade", value: $paperSoft, range: 0...100, neutral: 35); AdjustSlider("Reforço da tinta", value: $ink, range: 0...100, neutral: 30)
            Button("Tirar o papel") {
                let t = paper, s = paperSoft, b = ink
                session.cutout("Fundo de assinatura", empty: "Nada encontrado nesta foto.") { img, _, _ in let r = Regions.signature(img, threshold: t, smooth: s, boost: b); return (r.alpha, r.image) }
            }.buttonStyle(.gcp)
        }
        SkyPanel(session: session)
        CloudPhotoPanel(session: session)
        EditsList(session: session)
    }
    private var hint: String {
        switch session.selectTool {
        case .tap: "Toque no que quer apagar."
        case .wand: "Toque numa cor: a varinha marca a área parecida."
        case .brush: "Pinte sobre o que quer apagar."
        case .box: "Arraste uma caixa ao redor do objeto."
        }
    }
    private func start() { Busy.shared.run("Preparando a foto…") { _ = try await session.loadWork(); session.erasing = false; session.mode = .select } }
    private func keep() {
        guard let sel = session.selection, let w = session.work else { return }
        session.cutout("Recortar objeto", empty: "Selecione algo primeiro") { img, _, sp in (Regions.refine(img, GrayOps.resize(sel, w.width, w.height, img.width, img.height), space: sp), nil) }
    }
    private func subject(_ inverse: Bool) {
        session.cutout(inverse ? "Remover o assunto" : "Remover fundo", empty: "Não achei um assunto em destaque nesta foto. Use a seleção manual.") { _, cg, _ in
            guard let m = PhotoVision.subjects(cg, instances: false).first ?? PhotoVision.people(cg, instances: false).first else { return nil }
            return (inverse ? m.map { 255 - $0 } : m, nil)
        }
    }
    private func key() {
        guard let c = session.keyColor else { return }
        let q = DevelopEngine.rgb(c).map { UInt8(($0 * 255).rounded()) }, seed = linked ? session.keySeed : nil, t = keyTolerance, s = keySoft, d = despill, i = invert
        session.cutout("Remover cor", empty: "Nada encontrado nesta foto.") { img, _, _ in
            let r = Regions.colorKey(img, samples: [q], tolerance: t, softness: s, seeds: seed.map { [CGPoint(x: $0.x * CGFloat(img.width), y: $0.y * CGFloat(img.height))] }, despill: d, invert: i)
            return (r.alpha, r.image)
        }
    }
}

struct SkyPanel: View {
    @ObservedObject var session: EditorSession
    @State private var harmony = 40.0
    @State private var blend = 100.0
    @State private var photo: PhotosPickerItem?
    @State private var thumbs: [String: CGImage] = [:]
    var body: some View {
        PanelSection("Mudar céu", open: false) {
            Text("Troca o céu por um pronto ou por uma foto sua.").font(.footnote)
            AdjustSlider("Harmonizar luz e cor", value: $harmony, range: 0...100, neutral: 40); AdjustSlider("Mistura", value: $blend, range: 5...100, neutral: 100)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 8) {
                ForEach(SkyArt.order, id: \.self) { id in
                    let name = SkyArt.defs[id]?.name ?? id
                    Button { apply(id, nil) } label: {
                        VStack(spacing: 4) {
                            Color.gray.opacity(0.2).overlay { if let i = thumbs[id] { Image(decorative: i, scale: 1).resizable().scaledToFill() } }.frame(height: 56).clipShape(RoundedRectangle(cornerRadius: 8))
                            Text(L(name)).font(.caption2)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(Text(L(name)))
                }
            }
            PhotosPicker("Usar uma foto minha", selection: $photo, matching: .images).buttonStyle(.gcp)
                .onChange(of: photo) { _, v in
                    guard let v else { return }
                    photo = nil
                    Task { do { if let c = try await PickedPhoto.load(v) { apply("", c) } else { throw MediaFailure.noImage } } catch { session.library.error = error.localizedDescription } }
                }
                .task { for id in SkyArt.order where thumbs[id] == nil { thumbs[id] = try? await PhotoRenderer.work { SkyArt.draw(id, 200, 130) } } }
        }
    }
    private func apply(_ id: String, _ custom: CGImage?) {
        let h = harmony / 100
        // Um céu novo substitui o anterior.
        if let old = session.s.edits.last(where: { $0.name == "Mudar céu" }) { session.edit { $0.edits.removeAll { $0.id == old.id } } }
        session.pixelEdit("Mudar céu", empty: "Não achei céu nesta foto. Tente uma foto com o céu aparecendo no alto.", amount: blend / 100) { img, cg in
            // Acha o céu em tamanho menor: a textura fina atrapalha.
            let k = min(1, 1200 / Double(max(img.width, img.height))), w = max(1, Int(Double(img.width) * k)), hh = max(1, Int(Double(img.height) * k)), sp = PhotoRenderer.space(cg)
            guard let s = PixelImage(cg, space: sp, width: w, height: hh), let m0 = Regions.sky(s) else { return false }
            let m = Regions.refine(img, GrayOps.resize(m0, w, hh, img.width, img.height), space: sp)
            guard let sky = custom ?? SkyArt.draw(id, min(2400, img.width), max(2, min(2400, img.width) * img.height / img.width)) else { throw MediaFailure.noImage }
            img = SkyArt.compose(img, m, sky: sky, photo: custom != nil, harmonize: h)
            return true
        }
    }
}

extension Regions {
    /// Assinatura e carimbos: estima o papel ao redor e deixa só a tinta.
    static func signature(_ img: PixelImage, threshold: Double, smooth: Double, boost: Double) -> (alpha: [UInt8], image: PixelImage) {
        let w = img.width, h = img.height, n = w * h
        let l: [Float] = (0..<n).map { img.luma($0) }
        // Papel = o tom mais claro ao redor (sombras da foto não viram tinta).
        let k = max(1, max(w, h) / 400), sw = max(1, w / k), sh = max(1, h / k)
        var top = [UInt8](repeating: 0, count: sw * sh)
        for y in 0..<sh { for x in 0..<sw { var m: Float = 0; for yy in stride(from: y * k, to: min(h, (y + 1) * k), by: 1) { for xx in stride(from: x * k, to: min(w, (x + 1) * k), by: 1) { m = max(m, l[yy * w + xx]) } }; top[y * sw + x] = UInt8(max(0, min(255, m))) } }
        let paper = GrayOps.resize(GrayOps.blur(GrayOps.grow(top, sw, sh, 10), sw, sh, 8), sw, sh, w, h)
        let t = Float(8 + threshold * 0.9), soft = Float(4 + smooth * 0.9)
        var a = [UInt8](repeating: 0, count: n), out = img
        for p in 0..<n {
            let i = p * 4, c = [Float(img.data[i]), Float(img.data[i + 1]), Float(img.data[i + 2])]
            let sat = (c.max() ?? 0) - (c.min() ?? 0), d = Float(paper[p]) - l[p] + sat * 0.35
            let v = PixelMath.smooth(t - soft / 2, t + soft / 2, d)
            a[p] = UInt8(min(1, v * Float(1 + boost / 100)) * 255)
            if v > 0 { for q in 0..<3 { out.data[i + q] = UInt8(max(0, min(255, c[q] * Float(1 - boost / 200)))) } }
        }
        return (a, out)
    }
}
