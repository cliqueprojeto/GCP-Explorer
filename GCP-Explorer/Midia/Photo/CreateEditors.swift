import SwiftUI

extension MediaItem { var stem: String { (originalName as NSString).deletingPathExtension } }

extension PhotoDocument {
    private static var settle: Task<Void, Never>?
    /// Alterações contínuas (cor, controles deslizantes) viram um único passo de desfazer.
    func smooth(_ id: UUID?, _ change: (inout PhotoLayer) -> Void) {
        beginGesture(); liveLayer(id, change)
        Self.settle?.cancel()
        Self.settle = Task { try? await Task.sleep(for: .milliseconds(500)); if !Task.isCancelled { self.endGesture() } }
    }
    func settleGesture() { Self.settle?.cancel(); endGesture() }
    func binding<V>(_ kp: WritableKeyPath<PhotoLayer, V>, _ fallback: V) -> Binding<V> {
        let id = selectedLayer
        return Binding(get: { self.selection?[keyPath: kp] ?? fallback }, set: { v in self.smooth(id) { $0[keyPath: kp] = v } })
    }
}

/// Paleta + cor livre.
struct ColorRow: View {
    let title: String
    @Binding var color: String
    var alpha = false
    @ObservedObject private var tools = CreateTools.shared
    @Environment(\.palette) private var p
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(L(title)).font(.subheadline)
                Spacer()
                ColorPicker(L(title), selection: Binding(get: { Color(css: color) }, set: { color = $0.css; tools.remember($0.css) }), supportsOpacity: alpha).labelsHidden()
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) { ForEach(CreateTools.palette + tools.d.recent, id: \.self) { swatch($0) } }
            }
        }
    }
    private func swatch(_ c: String) -> some View {
        let on = color == c
        return Button { color = c } label: {
            Circle().fill(Color(css: c)).frame(width: 28, height: 28)
                .overlay(Circle().stroke(on ? p.accent : p.text.opacity(0.25), lineWidth: on ? 3 : 1))
                .frame(width: 38, height: 40).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(Text("\(L("Cor")) \(c)")).accessibilityAddTraits(on ? .isSelected : [])
    }
}
/// Cor opcional com interruptor.
struct OptionalColorRow: View {
    let title: String
    @Binding var color: String?
    var initial = "#ffffff"
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(L(title), isOn: Binding(get: { color != nil }, set: { color = $0 ? initial : nil })).font(.subheadline)
            if color != nil { ColorRow(title: "Cor", color: Binding(get: { color ?? initial }, set: { color = $0 }), alpha: true) }
        }
    }
}
struct IconButton: View {
    let title: String, icon: String
    var on = false
    let action: () -> Void
    @Environment(\.palette) private var p
    init(_ title: String, _ icon: String, on: Bool = false, action: @escaping () -> Void) { self.title = title; self.icon = icon; self.on = on; self.action = action }
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).frame(minWidth: 40, minHeight: 40)
                .foregroundStyle(on ? p.background : p.text).background(on ? p.accent : p.surface, in: RoundedRectangle(cornerRadius: 9)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(Text(L(title))).accessibilityAddTraits(on ? .isSelected : []).help(L(title))
    }
}
struct Chip<Label: View>: View {
    var on = false
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @Environment(\.palette) private var p
    var body: some View {
        Button(action: action) {
            label().padding(.horizontal, 12).frame(minHeight: 40).foregroundStyle(on ? p.background : p.text)
                .background(on ? p.accent : p.surface, in: RoundedRectangle(cornerRadius: 9)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - Propriedades da camada

/// Todos os ajustes da camada escolhida; usado nos três painéis.
struct LayerInspector: View {
    @ObservedObject var doc: PhotoDocument
    @ObservedObject private var tools = CreateTools.shared

    var body: some View {
        if let l = doc.selection {
            VStack(alignment: .leading, spacing: 12) {
                PanelSection(l.kind.title) { content(l) }
                if !l.kind.isEffect {
                    PanelSection("Estilos da camada", open: false) { styles(l) }
                    PanelSection("Animação", open: l.anim != nil) { AnimationSection(doc: doc) }
                }
                if l.kind == .image { PanelSection("Ajustes da camada", open: false) { adjust(l) } }
                PanelSection("Posição", open: false) { placement(l) }
            }
        }
    }
    static func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
    static func degrees(_ v: Double) -> String { "\(Int(v.rounded()))°" }
    static func two(_ v: Double) -> String { String(format: "%.2f", v) }
    private func slider(_ t: String, _ kp: WritableKeyPath<PhotoLayer, Double>, _ r: ClosedRange<Double>, step: Double = 1, neutral: Double = 0, format: ((Double) -> String)? = nil) -> some View {
        AdjustSlider(t, value: doc.binding(kp, neutral), range: r, step: step, neutral: neutral, format: format) { if !$0 { doc.settleGesture() } }
    }
    private func flag(_ t: String, _ kp: WritableKeyPath<PhotoLayer, Bool>) -> some View {
        Toggle(L(t), isOn: doc.binding(kp, false)).font(.subheadline)
    }

    @ViewBuilder private func content(_ l: PhotoLayer) -> some View {
        if [.text, .balloon, .counter].contains(l.kind) { text(l) }
        if l.kind == .balloon { balloon(l) }
        if hasColor(l) { ColorRow(title: "Cor", color: doc.binding(\.color, "#ff3b30"), alpha: true) }
        specific(l)
        slider("Opacidade", \.opacity, 0.05...1, step: 0.01, neutral: 1, format: Self.percent)
    }
    @ViewBuilder private func specific(_ l: PhotoLayer) -> some View {
        switch l.kind {
        case .pen:
            ChoiceChips(options: BrushTip.allCases.map { ($0, $0.title) }, selection: doc.binding(\.tip, .round))
            slider("Espessura", \.lineWidth, 1...120, neutral: 8)
            if l.tip.isPixel {
                slider("Dureza", \.hardness, 0...1, step: 0.01, neutral: 0.75, format: Self.percent)
                slider("Fluxo", \.flow, 0.05...1, step: 0.01, neutral: 1, format: Self.percent)
            }
            if l.tip == .flat || l.tip == .calligraphy { slider("Ângulo", \.tipAngle, 0...180, neutral: 35, format: Self.degrees) }
        case .highlighter: slider("Espessura", \.lineWidth, 6...150, neutral: 34)
        case .line, .arrow, .rect, .ellipse: shape(l)
        case .spotlight: slider("Escurecer em volta", \.strength, 5...95, neutral: 55); flag("Área redonda", \.round)
        case .blur, .pixelate: slider("Intensidade", \.strength, 2...80, neutral: 14); flag("Área redonda", \.round)
        case .sticker:
            if case .badge = l.sticker { Button { tools.badge = l.id } label: { Label("Personalizar o selo", systemImage: "character.cursor.ibeam") }.buttonStyle(.gcp) }
        default: EmptyView()
        }
    }
    private func hasColor(_ l: PhotoLayer) -> Bool {
        if l.kind.isEffect || l.kind == .image { return false }
        guard l.kind == .sticker, let s = l.sticker else { return true }
        switch s { case .symbol, .icon, .vector: return true; case .emoji, .badge: return false }
    }
    private func against(_ l: PhotoLayer) -> String { LayerColor.contrast(l.color, "#111111") > 4 ? "#111111" : "#ffffff" }

    @ViewBuilder private func text(_ l: PhotoLayer) -> some View {
        Button { tools.editing = l.id } label: { Label("Editar texto", systemImage: "character.cursor.ibeam").frame(maxWidth: .infinity) }.buttonStyle(.gcpPrimary)
        if l.kind != .counter {
            FontPicker(font: doc.binding(\.text.font, "sans"))
            slider("Tamanho do texto", \.text.size, 8...400, neutral: 60)
            HStack(spacing: 6) {
                IconButton("Negrito", "bold", on: l.text.bold) { doc.updateLayer(l.id) { $0.text.bold.toggle() } }
                IconButton("Itálico", "italic", on: l.text.italic) { doc.updateLayer(l.id) { $0.text.italic.toggle() } }
                IconButton("Maiúsculas", "textformat.size.larger", on: l.text.upper) { doc.updateLayer(l.id) { $0.text.upper.toggle() } }
                Spacer(minLength: 0)
                ForEach(LayerText.Align.allCases, id: \.self) { a in
                    IconButton(a == .left ? "Alinhar à esquerda" : a == .right ? "Alinhar à direita" : "Centralizar",
                               a == .left ? "text.alignleft" : a == .right ? "text.alignright" : "text.aligncenter", on: l.text.align == a) { doc.updateLayer(l.id) { $0.text.align = a } }
                }
            }
            slider("Espaço entre letras", \.text.spacing, -0.1...0.5, step: 0.01, format: Self.two)
            slider("Entrelinhas", \.text.lineHeight, 0.8...2.2, step: 0.05, neutral: 1.25, format: Self.two)
        }
        if l.kind == .text { textLook(l) }
    }
    @ViewBuilder private func textLook(_ l: PhotoLayer) -> some View {
        slider("Curvar", \.text.curve, -100...100)
        slider("Largura máxima", \.text.maxWidth, 0.1...1, step: 0.01, neutral: 0.92, format: Self.percent)
        OptionalColorRow(title: "Contorno", color: doc.binding(\.text.outline, nil), initial: against(l))
        if l.text.outline != nil { slider("Espessura do contorno", \.text.outlineWidth, 0.02...0.35, step: 0.005, neutral: 0.125, format: Self.percent) }
        OptionalColorRow(title: "Fundo", color: doc.binding(\.text.background, nil), initial: against(l))
        if l.text.background != nil { slider("Cantos arredondados", \.text.backgroundRadius, 0...1, step: 0.01, neutral: 0.25, format: Self.percent) }
        DisclosureGroup(L("Mais efeitos de texto")) { VStack(alignment: .leading, spacing: 10) { textExtras(l) }.padding(.top, 8) }.font(.subheadline)
        Text("Estilos de texto").font(.subheadline)
        TextStyleStrip { s in doc.updateLayer(l.id) { s.apply(to: &$0) } }
    }
    private func gradientColor(_ i: Int) -> Binding<String> {
        let id = doc.selectedLayer
        return Binding(get: { let g = doc.selection?.text.gradient ?? []; return g.indices.contains(i) ? g[i] : "#ffffff" },
                       set: { v in doc.smooth(id) { if $0.text.gradient?.indices.contains(i) == true { $0.text.gradient?[i] = v } } })
    }
    @ViewBuilder private func textExtras(_ l: PhotoLayer) -> some View {
        Toggle("Degradê", isOn: Binding(get: { l.text.gradient != nil }, set: { on in doc.updateLayer(l.id) { $0.text.gradient = on ? ["#fff176", "#ff6d00"] : nil } })).font(.subheadline)
        if l.text.gradient != nil { ColorRow(title: "Cor 1", color: gradientColor(0)); ColorRow(title: "Cor 2", color: gradientColor(1)) }
        slider("Profundidade 3D", \.text.extrude, 0...0.3, step: 0.005, format: Self.percent)
        if l.text.extrude > 0 { ColorRow(title: "Cor da lateral", color: doc.binding(\.text.extrudeColor, "#111111")) }
        slider("Inclinar", \.text.skew, -0.5...0.5, step: 0.01, format: Self.two)
        OptionalColorRow(title: "Brilho neon", color: doc.binding(\.text.glow, nil), initial: "#ff2d92")
        OptionalColorRow(title: "Moldura", color: doc.binding(\.text.frame, nil), initial: l.color)
        Toggle("Explosão atrás do texto", isOn: Binding(get: { l.text.burst != nil }, set: { on in doc.updateLayer(l.id) { $0.text.burst = on ? .init() : nil } })).font(.subheadline)
        if l.text.burst != nil {
            ColorRow(title: "Cor da explosão", color: Binding(get: { doc.selection?.text.burst?.fill ?? "#ffd60a" }, set: { v in doc.smooth(l.id) { $0.text.burst?.fill = v } }))
        }
    }
    @ViewBuilder private func balloon(_ l: PhotoLayer) -> some View {
        ChoiceChips(options: LayerBalloon.Kind.allCases.map { ($0, $0.title) }, selection: doc.binding(\.balloon.kind, .speech))
        ColorRow(title: "Fundo", color: doc.binding(\.balloon.fill, "#ffffff"), alpha: true)
        ColorRow(title: "Contorno", color: doc.binding(\.balloon.stroke, "#111111"))
        slider("Espessura do contorno", \.balloon.strokeWidth, 0...20, step: 0.5, neutral: 4)
        flag("Rabicho", \.balloon.tail)
        Text("Arraste a bolinha para apontar quem fala. Dois cliques editam o texto.").font(.caption).foregroundStyle(.secondary)
    }
    @ViewBuilder private func shape(_ l: PhotoLayer) -> some View {
        slider("Espessura", \.lineWidth, l.kind.isLine ? 1...80 : 0...80, neutral: 8)
        if l.kind == .arrow {
            ChoiceChips(options: LayerShape.Arrow.allCases.map { ($0, $0.title) }, selection: doc.binding(\.shape.arrow, .tapered))
            flag("Duas pontas", \.shape.both)
            if l.shape.arrow == .line { flag("Ponta aberta", \.shape.openHead) }
        }
        if l.kind.isLine { flag("Curva", \.shape.curve) } else {
            OptionalColorRow(title: "Preenchimento", color: doc.binding(\.shape.fill, nil), initial: l.color)
            if l.kind == .rect { slider("Cantos arredondados", \.shape.radius, 0...300) }
        }
        if !(l.kind == .arrow && l.shape.arrow != .line) { flag("Tracejado", \.shape.dash) }
        if l.shape.fill != nil || (l.kind == .arrow && l.shape.arrow != .line) { flag("Brilho", \.shape.gloss) }
        OptionalColorRow(title: "Borda externa", color: doc.binding(\.shape.edge, nil), initial: "#ffffff")
    }
    @ViewBuilder private func styles(_ l: PhotoLayer) -> some View {
        flag("Sombra", \.style.shadow)
        if l.style.shadow {
            ColorRow(title: "Cor da sombra", color: doc.binding(\.style.shadowColor, "#0000006b"), alpha: true)
            AdjustSlider("Tamanho da sombra", value: Binding(get: { doc.selection?.style.shadowSize ?? 6 }, set: { v in doc.smooth(l.id) { $0.style.shadowSize = v } }), range: 1...60, step: 0.5, neutral: 6) { if !$0 { doc.settleGesture() } }
        }
        OptionalColorRow(title: "Brilho externo", color: doc.binding(\.style.glow, nil), initial: "#ffffff")
        if l.style.glow != nil { slider("Tamanho do brilho", \.style.glowSize, 2...80, neutral: 18) }
        OptionalColorRow(title: "Contorno", color: doc.binding(\.style.outline, nil), initial: "#ffffff")
        if l.style.outline != nil { slider("Espessura do contorno", \.style.outlineWidth, 1...40, step: 0.5, neutral: 4) }
        slider("Relevo", \.style.bevel, 0...40)
    }
    @ViewBuilder private func adjust(_ l: PhotoLayer) -> some View {
        slider("Brilho", \.adjust.brightness, -100...100)
        slider("Contraste", \.adjust.contrast, -100...100)
        slider("Saturação", \.adjust.saturation, -100...100)
        slider("Matiz", \.adjust.hue, -180...180, format: Self.degrees)
        slider("Desfoque", \.adjust.blur, 0...100)
    }
    @ViewBuilder private func placement(_ l: PhotoLayer) -> some View {
        slider("Girar", \.rotation, -180...180, format: Self.degrees)
        HStack(spacing: 8) {
            IconButton("Espelhar na horizontal", "arrow.left.and.right.righttriangle.left.righttriangle.right", on: l.flipH) { doc.updateLayer(l.id) { $0.flipH.toggle() } }
            IconButton("Espelhar na vertical", "arrow.up.and.down.righttriangle.up.righttriangle.down", on: l.flipV) { doc.updateLayer(l.id) { $0.flipV.toggle() } }
            IconButton("Centralizar na horizontal", "align.horizontal.center") { doc.updateLayer(l.id) { $0.x = 0.5 } }
            IconButton("Centralizar na vertical", "align.vertical.center") { doc.updateLayer(l.id) { $0.y = 0.5 } }
        }
    }
}

struct AnimationSection: View {
    @ObservedObject var doc: PhotoDocument
    var body: some View {
        if let l = doc.selection {
            let none: [(LayerAnimKind?, String)] = [(nil, "Nenhuma")]
            ChoiceChips(options: none + LayerAnimKind.ordered(for: l.kind).map { (Optional($0), $0.title) }, selection: kind(l))
            if l.anim != nil {
                AdjustSlider("Velocidade", value: field(\.speed, 1), range: 0.25...3, step: 0.05, neutral: 1, format: { String(format: "%.2f×", $0) }) { if !$0 { doc.settleGesture() } }
                AdjustSlider("Atraso", value: field(\.delay, 0), range: 0...0.95, step: 0.05, neutral: 0, format: LayerInspector.percent) { if !$0 { doc.settleGesture() } }
                Button("Aplicar a todas as camadas") {
                    guard let a = doc.selection?.anim else { return }
                    doc.commit { s in for i in s.layers.indices where !s.layers[i].kind.isEffect { s.layers[i].anim = a } }
                }.buttonStyle(.gcp)
            }
        }
    }
    private func kind(_ l: PhotoLayer) -> Binding<LayerAnimKind?> {
        Binding(get: { l.anim?.type }, set: { v in
            doc.updateLayer(l.id) { x in
                if let v { var a = x.anim ?? LayerAnimation(); a.type = v; x.anim = a } else { x.anim = nil }
            }
        })
    }
    private func field(_ kp: WritableKeyPath<LayerAnimation, Double>, _ d: Double) -> Binding<Double> {
        let id = doc.selectedLayer
        return Binding(get: { doc.selection?.anim?[keyPath: kp] ?? d }, set: { v in doc.smooth(id) { $0.anim?[keyPath: kp] = v } })
    }
}

struct FontPicker: View {
    @Binding var font: String
    @State private var system = false
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(LayerFont.options, id: \.id) { o in chip(o.id, o.title) }
                if font.hasPrefix("ios:") { chip(font, String(font.dropFirst(4))) }
                Button { system = true } label: { Label("Fontes do sistema", systemImage: "textformat") }.buttonStyle(.gcp)
            }
        }
        .sheet(isPresented: $system) {
            NavigationStack {
                List(UIFont.familyNames.sorted(), id: \.self) { f in
                    Button { font = "ios:" + f; system = false } label: { Text(verbatim: f).font(.custom(f, size: 20)).frame(minHeight: 40) }
                }.navigationTitle("Fontes do sistema").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { system = false } } }
            }.themed()
        }
    }
    private func chip(_ id: String, _ title: String) -> some View {
        Chip(on: font == id) { font = id } label: { Text(L(title)).font(Font(LayerFont.make(id, size: 17, bold: false, italic: false))) }
    }
}

// MARK: - Estilos de texto

struct TextStylePreset: Identifiable {
    let id: String, title: String, sample: String
    /// Fração do menor lado.
    let size: Double
    var rotation = 0.0
    let set: (inout PhotoLayer) -> Void

    /// Troca o visual mantendo o conteúdo e o tamanho.
    func apply(to l: inout PhotoLayer) {
        var t = LayerText()
        t.string = l.text.string; t.size = l.text.size; t.maxWidth = l.text.maxWidth; t.align = l.text.align; t.curve = l.text.curve; t.lineHeight = l.text.lineHeight
        l.text = t; l.style = LayerStyle(); l.opacity = 1; l.color = "#ffffff"
        set(&l)
    }
    func layer(_ text: String? = nil, x: Double = 0.5, y: Double = 0.5) -> PhotoLayer {
        var l = PhotoLayer(kind: .text); l.x = x; l.y = y
        l.text.string = text ?? L(sample); l.text.size = size * 1000
        apply(to: &l)
        l.rotation = id == "sfx" ? Double.random(in: -10...10) : rotation
        return l
    }
    static func named(_ id: String) -> TextStylePreset { all.first { $0.id == id } ?? all[0] }
    static let all: [TextStylePreset] = [
        .init(id: "hq_title", title: "Título de HQ", sample: "Aventura!", size: 0.11) { $0.text.font = "comicbold"; $0.color = "#ffd60a"; $0.text.outline = "#111111"; $0.text.outlineWidth = 0.1; $0.text.extrude = 0.07; $0.text.extrudeColor = "#d62828"; $0.text.upper = true; $0.text.skew = -0.1 },
        .init(id: "sfx", title: "Onomatopeia", sample: "POW!", size: 0.1) { $0.text.font = "comicbold"; $0.text.gradient = ["#fff176", "#ff6d00"]; $0.color = "#ffb300"; $0.text.outline = "#111111"; $0.text.outlineWidth = 0.12; $0.text.burst = .init(fill: "#ff1744"); $0.text.upper = true; $0.text.skew = -0.12 },
        .init(id: "meme", title: "Meme", sample: "Quando dá certo", size: 0.08) { $0.text.font = "impact"; $0.text.outline = "#000000"; $0.text.outlineWidth = 0.14; $0.text.upper = true; $0.text.align = .center },
        .init(id: "cover", title: "Capa de revista", sample: "Edição Especial", size: 0.12) { $0.text.font = "elegant"; $0.text.bold = true; $0.style.shadow = true; $0.text.spacing = -0.01 },
        .init(id: "headline", title: "Manchete", sample: "Última hora", size: 0.07) { $0.text.font = "poster"; $0.text.background = "#111111"; $0.text.backgroundRadius = 0.05; $0.text.upper = true; $0.text.spacing = 0.04 },
        .init(id: "invite", title: "Convite", sample: "Você está convidado", size: 0.07) { $0.text.font = "script"; $0.color = "#b5838d" },
        .init(id: "neon", title: "Neon", sample: "Aberto", size: 0.08) { $0.text.font = "marker"; $0.text.glow = "#ff2d92" },
        .init(id: "tag", title: "Pichação", sample: "Arte de rua", size: 0.07, rotation: -3.4) { $0.text.font = "marker"; $0.color = "#e53935"; $0.text.outline = "#ffffff"; $0.text.outlineWidth = 0.06; $0.style.shadow = true },
        .init(id: "caption", title: "Legenda", sample: "No dia seguinte…", size: 0.035) { $0.text.font = "letter"; $0.text.bold = true; $0.color = "#111111"; $0.text.background = "#fff3b0"; $0.text.backgroundRadius = 0.05 },
        .init(id: "watermark", title: "Marca-d’água", sample: "© Seu nome", size: 0.04) { $0.text.bold = true; $0.opacity = 0.45; $0.text.upper = true; $0.text.spacing = 0.25 },
        .init(id: "retro", title: "Retrô", sample: "Anos 80", size: 0.1) { $0.text.font = "poster"; $0.text.gradient = ["#ff6b6b", "#ffd93d"]; $0.color = "#ff6b6b"; $0.text.extrude = 0.06; $0.text.extrudeColor = "#4d194d"; $0.text.upper = true },
        .init(id: "stamp", title: "Carimbo", sample: "Aprovado", size: 0.06, rotation: -8) { $0.text.font = "poster"; $0.color = "#c1121f"; $0.text.frame = "#c1121f"; $0.text.upper = true; $0.text.spacing = 0.08; $0.opacity = 0.85 },
        .init(id: "manga_sfx", title: "Som de mangá", sample: "DOKI DOKI", size: 0.1, rotation: 6.9) { $0.text.font = "comic"; $0.color = "#111111"; $0.text.outline = "#ffffff"; $0.text.outlineWidth = 0.16; $0.text.skew = 0.18 },
        .init(id: "elegant", title: "Elegante", sample: "Memórias", size: 0.05) { $0.text.font = "elegant"; $0.color = "#f5e6c8"; $0.text.spacing = 0.12; $0.text.upper = true; $0.style.shadow = true },
    ]
    static let sfx = ["POW!", "BAM!", "BOOM!", "CABUM!", "ZAP!", "WHAM!", "CRASH!", "SPLASH!", "BANG!", "WOW!", "UAU!", "ZZZ...", "VRUUM!", "CLICK!", "SPLAT!", "HAHA!", "KAPOW!", "THUD!", "SOC!", "TCHAU!"]
}
struct TextStyleStrip: View {
    let pick: (TextStylePreset) -> Void
    @State private var images: [String: UIImage] = [:]
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(TextStylePreset.all) { s in
                    Button { pick(s) } label: {
                        VStack(spacing: 4) {
                            ZStack { Color(white: 0.45); if let i = images[s.id] { Image(uiImage: i).resizable().scaledToFit() } }
                                .frame(width: 112, height: 56).clipShape(RoundedRectangle(cornerRadius: 8))
                            Text(L(s.title)).font(.caption2).lineLimit(1)
                        }.frame(width: 112).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
        .task {
            let size = CGSize(width: 224, height: 112)
            for s in TextStylePreset.all where images[s.id] == nil {
                var l = s.layer(); l.rotation = 0; l.text.maxWidth = 0; l.text.size = 260
                let w = l.box(in: size).width
                if w > 200 { l.text.size *= 200 / w }
                let layer = l
                let im = await Task.detached { LayerRenderer.raster([layer], size: size) }.value
                if let im { images[s.id] = UIImage(cgImage: im) }
            }
        }
    }
}

// MARK: - Folhas

struct LayerTextEditor: View {
    @ObservedObject var doc: PhotoDocument
    let id: UUID?
    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            TextEditor(text: $text).font(.title3).focused($focused).padding().scrollContentBackground(.hidden)
                .navigationTitle("Editar texto").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Pronto") { save() }.keyboardShortcut(.return, modifiers: .command) }
                }
        }
        .presentationDetents([.medium, .large])
        .onAppear { text = doc.state.layers.first { $0.id == id }?.text.string ?? ""; focused = true }
    }
    private func save() {
        let t = text.trimmingCharacters(in: .newlines)
        if t.trimmingCharacters(in: .whitespaces).isEmpty { doc.deleteLayer(id) } else { doc.updateLayer(id) { $0.text.string = t } }
        dismiss()
    }
}

/// Texto, forma e cores de um selo; `insertNew` cria outro em vez de mudar `id`.
struct BadgeEditor: View {
    @ObservedObject var doc: PhotoDocument
    let id: UUID?
    var insertNew = false
    @State private var badge = LayerBadge()
    @ObservedObject private var store = CreateStore.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    StickerImage(sticker: .badge(badge), color: "#ffffff").frame(maxWidth: .infinity).frame(height: 140)
                    TextField(L("ex.: PROMOÇÃO"), text: $badge.text).textFieldStyle(.roundedBorder)
                    Text("Forma").font(.subheadline)
                    ChoiceChips(options: StickerCatalog.shared.badgeOrder.map { ($0, StickerCatalog.shared.badges[$0]?.name ?? $0) }, selection: $badge.shape)
                    Text("Cores").font(.subheadline)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack { ForEach(StickerCatalog.shared.palettes.filter { $0.count == 2 }, id: \.self) { pair($0) } }
                    }
                    ColorRow(title: "Fundo", color: $badge.bg); ColorRow(title: "Texto", color: $badge.fg)
                    Button { store.addBadge(badge); Busy.shared.say(L("Modelo salvo em Selos")) } label: { Label("Salvar como modelo", systemImage: "square.and.arrow.down") }.buttonStyle(.gcp)
                }.padding()
            }
            .navigationTitle("Personalizar o selo").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(L(insertNew ? "Inserir" : "Pronto")) { save() }.disabled(badge.text.trimmingCharacters(in: .whitespaces).isEmpty) }
            }
        }
        .onAppear { if case .badge(let b)? = doc.state.layers.first(where: { $0.id == id })?.sticker { badge = b } }
    }
    private func pair(_ c: [String]) -> some View {
        Button { badge.bg = c[0]; badge.fg = c[1] } label: {
            Text(verbatim: "Aa").bold().foregroundStyle(Color(css: c[1])).frame(width: 44, height: 40).background(Color(css: c[0]), in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain).accessibilityLabel(Text(verbatim: "\(c[0]) \(c[1])"))
    }
    private func save() {
        let s = LayerSticker.badge(badge), canvas = doc.layerCanvas
        if insertNew { doc.addLayer(.sticker(s, size: 0.36, canvas: canvas)) }
        else {
            doc.updateLayer(id) { l in
                l.sticker = s
                l.fit(aspect: StickerCatalog.shared.aspect(s), width: l.w * canvas.width, canvas: canvas)
            }
        }
        dismiss()
    }
}
