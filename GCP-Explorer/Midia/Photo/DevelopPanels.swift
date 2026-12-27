import SwiftUI
import UniformTypeIdentifiers

// Painéis da revelação: ajustes, curvas, cores, máscaras, filtros, recorte, vinheta e lente.

extension EditorSession {
    func adjust(_ k: AdjustKey) -> Binding<Double> { Binding { self.s[k] } set: { self.doc.state.develop[k] = $0 } }
    func slider(_ title: String, _ path: WritableKeyPath<DevelopSettings, Double>, _ range: ClosedRange<Double> = -100...100, neutral: Double = 0, step: Double = 1, format: ((Double) -> String)? = nil) -> AdjustSlider {
        AdjustSlider(title, value: bind(path), range: range, step: step, neutral: neutral, format: format) { self.gesture($0) }
    }
    func hexBinding(_ get: @escaping () -> String, _ set: @escaping (String) -> Void) -> Binding<Color> { Binding { Color(css: get()) } set: { set($0.css) } }
}

struct PanelHeader: View {
    let title: String, hint: String
    @Environment(\.palette) private var palette
    init(_ t: String, _ h: String) { title = t; hint = h }
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(L(title)).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            if !hint.isEmpty { Text(L(hint)).font(.footnote).foregroundStyle(palette.dim) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
/// Botão ligado/desligado.
struct PanelToggle: View {
    let title: String, icon: String?, on: Bool, action: () -> Void
    init(_ t: String, icon: String? = nil, on: Bool, action: @escaping () -> Void) { title = t; self.icon = icon; self.on = on; self.action = action }
    var body: some View {
        Button(action: action) { if let icon { Label(L(title), systemImage: icon) } else { Text(L(title)) } }
            .buttonStyle(GCPButtonStyle(primary: on)).accessibilityAddTraits(on ? .isSelected : [])
    }
}
struct CompareButton: View {
    @ObservedObject var session: EditorSession
    var body: some View {
        Label("Segure para comparar", systemImage: "circle.lefthalf.filled").font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 40)
            .modifier(HoldStyle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { _ in if !session.comparing { session.comparing = true } }.onEnded { _ in session.comparing = false })
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { session.comparing.toggle() }
    }
    private struct HoldStyle: ViewModifier {
        @Environment(\.palette) private var p
        func body(content: Content) -> some View { content.background(p.surface, in: RoundedRectangle(cornerRadius: 9)).overlay(RoundedRectangle(cornerRadius: 9).stroke(p.text.opacity(0.14))).contentShape(Rectangle()) }
    }
}

// MARK: Ajustes

struct AdjustPanel: View {
    @ObservedObject var session: EditorSession
    let pro: Bool
    var body: some View {
        PanelHeader(pro ? "Revelação" : "Ajustes", "Luz, cor e detalhes, com prévia ao vivo.")
        HStack {
            Button { session.enhance() } label: { Label("Aprimorar", systemImage: "sparkles").frame(maxWidth: .infinity) }.buttonStyle(.gcpPrimary)
            Button("Redefinir", systemImage: "arrow.counterclockwise") {
                session.edit { d in var n = DevelopSettings(); n.edits = d.edits; n.geometry = d.geometry; d = n }
                session.maskID = nil
            }.buttonStyle(.gcp)
        }
        CompareButton(session: session)
        if let f = PhotoFilters.filter(session.s.filterID) {
            HStack {
                Text(L("Filtro {0} aplicado ({1}%) · os ajustes somam a ele", L(f.name), Int(session.s.filterStrength))).font(.footnote)
                Spacer()
                Button("Trocar") { session.tool = f.group == "comic" ? .comic : .filters }.buttonStyle(.gcp)
            }
        }
        if session.info?.raw != .notRaw { RawPanel(session: session) }
        if pro {
            HistogramPanel(session: session)
            PresetsPanel(session: session)
            WhiteBalancePanel(session: session)
            group("Luz", AdjustKey.light)
            PanelSection("Curva de tons") { CurvePanel(session: session) }
            group("Cor", [.saturation, .vibrance, .hue])
            PanelSection("Mixer de cores") { MixerPanel(session: session) }
            PanelSection("Gradação de cores") { GradePanel(session: session) }
            PanelSection("Detalhe") {
                keys([.clarity]); session.slider("Textura", \.texture); session.slider("Remover névoa", \.dehaze)
                AdjustSlider("Nitidez", value: session.adjust(.sharpness), range: AdjustKey.sharpness.range) { session.gesture($0) }
                session.slider("Raio", \.sharpRadius, 5...30, neutral: 10, format: { String(format: "%.1f", $0 / 10) })
                session.slider("Detalhe", \.sharpDetail, 0...100, neutral: 25)
                session.slider("Máscara de bordas", \.sharpMask, 0...100)
                keys([.blur])
            }
            PanelSection("Redução de ruído") { session.slider("Luminância", \.nrLum, 0...100); session.slider("Cor", \.nrColor, 0...100) }
            PanelSection("Efeitos") {
                keys(AdjustKey.effects)
                session.slider("Tamanho", \.grainSize, 0...100, neutral: 25); session.slider("Aspereza", \.grainRough, 0...100, neutral: 50)
            }
            PanelSection("Máscaras") { MasksPanel(session: session) }
        } else {
            group("Luz", AdjustKey.light); group("Cor", AdjustKey.color); group("Detalhe", AdjustKey.detail); group("Efeitos", AdjustKey.effects)
        }
    }
    private func group(_ t: String, _ k: [AdjustKey]) -> some View { PanelSection(t) { keys(k) } }
    private func keys(_ k: [AdjustKey]) -> some View { ForEach(k) { key in AdjustSlider(key.label, value: session.adjust(key), range: key.range) { session.gesture($0) } } }
}

struct RawPanel: View {
    @ObservedObject var session: EditorSession
    @Environment(\.palette) private var palette
    private var on: Bool { session.s.raw != nil }
    var body: some View {
        PanelSection("Arquivo cru (RAW)") {
            if session.info?.raw == .previewOnly {
                Label("O sistema não revela o arquivo cru desta câmera. A edição usa a prévia embutida pela câmera, com menos margem para recuperar luzes e sombras.", systemImage: "info.circle").font(.footnote).foregroundStyle(palette.dim)
            } else {
                field("Exposição", \.exposure, -4...4, 0.05); field("Curva da câmera", \.boost, 0...1, 0.05, neutral: 1); field("Sombras", \.shadowBoost, 0...2, 0.05)
                optional("Ruído de luminância", \.noiseLuma, 0...1, 0.5); optional("Ruído de cor", \.noiseColor, 0...1, 0.5); optional("Nitidez", \.sharpness, 0...1, 0.5); optional("Detalhe", \.detail, 0...3, 1)
                optional("Temperatura (K)", \.temperature, 2000...12000, 5500, step: 50); optional("Matiz verde/magenta", \.tint, -150...150, 0, step: 1)
                Toggle("Correção de lente embutida", isOn: Binding { session.s.raw?.lensCorrection ?? false } set: { v in session.edit { var r = $0.raw ?? RawSettings(); r.lensCorrection = v; $0.raw = r } })
                if on { Button("Restaurar o arquivo cru") { session.edit { $0.raw = nil } }.buttonStyle(.gcp) }
            }
        }
    }
    private func field(_ t: String, _ k: WritableKeyPath<RawSettings, Double>, _ r: ClosedRange<Double>, _ step: Double, neutral: Double = 0) -> some View {
        AdjustSlider(t, value: Binding { (session.s.raw ?? RawSettings())[keyPath: k] } set: { v in var x = session.s.raw ?? RawSettings(); x[keyPath: k] = v; session.doc.state.develop.raw = x }, range: r, step: step, neutral: neutral) { session.gesture($0) }
    }
    /// Sem valor = o que a câmera pede.
    private func optional(_ t: String, _ k: WritableKeyPath<RawSettings, Double?>, _ r: ClosedRange<Double>, _ start: Double, step: Double = 0.05) -> some View {
        let v = session.s.raw?[keyPath: k] ?? nil
        return AdjustSlider(t, value: Binding { v ?? start } set: { n in var x = session.s.raw ?? RawSettings(); x[keyPath: k] = n; session.doc.state.develop.raw = x }, range: r, step: step, neutral: start, format: v == nil ? { _ in L("Automático") } : nil) { session.gesture($0) }
    }
}

struct HistogramPanel: View {
    @ObservedObject var session: EditorSession
    @Environment(\.palette) private var palette
    var body: some View {
        PanelSection("Histograma") {
            Canvas { c, size in
                let h = session.histogram
                c.blendMode = .plusLighter
                for (v, col) in [(h.r, Color.red), (h.g, .green), (h.b, .blue)] {
                    var p = Path(); p.move(to: CGPoint(x: 0, y: size.height))
                    for i in 0..<256 { p.addLine(to: CGPoint(x: CGFloat(i) / 255 * size.width, y: size.height * (1 - CGFloat(v[i].squareRoot())))) }
                    p.addLine(to: CGPoint(x: size.width, y: size.height)); p.closeSubpath()
                    c.fill(p, with: .color(col.opacity(0.6)))
                }
            }.frame(height: 90).background(.black, in: RoundedRectangle(cornerRadius: 8)).accessibilityLabel(Text("Histograma"))
            HStack {
                Text(verbatim: L("Sombras") + String(format: " %.1f%%", session.histogram.low)).foregroundStyle(session.histogram.low > 1 ? palette.accent : palette.dim)
                Spacer()
                PanelToggle("Cortes", icon: "exclamationmark.triangle", on: session.showClip) { session.showClip.toggle() }
                Spacer()
                Text(verbatim: L("Realces") + String(format: " %.1f%%", session.histogram.high)).foregroundStyle(session.histogram.high > 1 ? palette.accent : palette.dim)
            }.font(.footnote.monospacedDigit())
        }
    }
}

struct PresetsPanel: View {
    @ObservedObject var session: EditorSession
    @ObservedObject private var mine = DevelopShelf.shared.presets
    @State private var base: DevelopSettings?
    @State private var chosen: DevelopPreset?
    @State private var amount = 100.0
    @State private var naming = false
    @State private var name = ""
    var body: some View {
        PanelSection("Predefinições") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) {
                ForEach(DevelopPreset.builtin) { p in button(p, L(p.name)) }
                ForEach(mine.value) { p in button(p, p.name).contextMenu { Button("Excluir", systemImage: "trash", role: .destructive) { mine.value.removeAll { $0.id == p.id } } } }
            }
            if let p = chosen, base != nil {
                AdjustSlider("Intensidade", value: Binding { amount } set: { amount = $0; if let b = base { session.doc.state.develop = p.applied(to: b, k: amount / 100) } }, range: 0...200, neutral: 100) { session.gesture($0) }
            }
            Button("Salvar predefinição", systemImage: "plus") { name = ""; naming = true }.buttonStyle(.gcp)
        }
        .alert("Salvar predefinição", isPresented: $naming) {
            TextField("Nome da predefinição", text: $name)
            Button("Salvar") {
                let n = name.trimmingCharacters(in: .whitespaces)
                guard !n.isEmpty else { return }
                mine.value.append(DevelopPreset(id: UUID().uuidString, name: n, settings: session.s.transferable))
                Busy.shared.say(L("Predefinição “{0}” salva.", n))
            }
            Button("Cancelar", role: .cancel) {}
        }
    }
    private func button(_ p: DevelopPreset, _ title: String) -> some View {
        Button {
            // Trocar de predefinição parte sempre do estado anterior à primeira.
            if chosen == nil || base == nil || session.s != base.flatMap({ b in chosen.map { $0.applied(to: b, k: amount / 100) } }) { base = session.s }
            chosen = p; amount = 100
            let user = mine.value.contains { $0.id == p.id }
            if let b = base { session.edit { $0 = p.applied(to: b, k: 1); if user { $0 = b; $0.paste(p.settings) } } }
            if user { chosen = nil; base = nil }
        } label: { Text(title).frame(maxWidth: .infinity) }
            .buttonStyle(GCPButtonStyle(primary: chosen?.id == p.id))
    }
}

struct WhiteBalancePanel: View {
    @ObservedObject var session: EditorSession
    var body: some View {
        PanelSection("Balanço de branco") {
            HStack {
                Menu {
                    ForEach(developWhiteBalances, id: \.name) { w in Button(L(w.name)) { session.edit { $0[.temperature] = w.t; $0[.tint] = w.i } } }
                } label: { Label(L(developWhiteBalances.first { $0.t == session.s[.temperature] && $0.i == session.s[.tint] }?.name ?? "Personalizado"), systemImage: "sun.max") }.buttonStyle(.gcp)
                PanelToggle("Conta-gotas de branco", icon: "eyedropper", on: session.mode == .pick(.white)) { session.mode = session.mode == .pick(.white) ? .view : .pick(.white) }
            }
            if session.mode == .pick(.white) { Text("Toque numa área que deveria ser cinza ou branca.").font(.footnote) }
            AdjustSlider(AdjustKey.temperature.label, value: session.adjust(.temperature)) { session.gesture($0) }
            AdjustSlider(AdjustKey.tint.label, value: session.adjust(.tint)) { session.gesture($0) }
        }
    }
}

struct CurvePanel: View {
    @ObservedObject var session: EditorSession
    @State private var points = true
    @State private var channel = CurveChannel.rgb
    @State private var active: Int?
    @Environment(\.palette) private var palette
    private var color: Color { switch channel { case .rgb: palette.text; case .r: .red; case .g: .green; case .b: .blue } }
    var body: some View {
        ChoiceChips(options: [(true, "Pontos"), (false, "Regiões")], selection: $points)
        if points {
            ChoiceChips(options: [(CurveChannel.rgb, "RGB"), (.r, "Vermelho"), (.g, "Verde"), (.b, "Azul")], selection: $channel)
            editor
            Text("Toque para criar um ponto; arraste para ajustar e dê dois toques para apagar.").font(.footnote).foregroundStyle(palette.dim)
            Button("Redefinir curva") { session.edit { $0.setCurve(channel, DevelopSettings.ident) } }.buttonStyle(.gcp).disabled(session.s.curve(channel) == DevelopSettings.ident)
        } else {
            graph(DevelopEngine.parametricLUT(session.s.pc)).frame(height: 150)
            session.slider("Realces", \.pc.highlights); session.slider("Claros", \.pc.lights); session.slider("Escuros", \.pc.darks); session.slider("Sombras", \.pc.shadows)
            Text("Divisão").font(.footnote)
            session.slider("Sombras", \.pc.s1, 10...40, neutral: 25); session.slider("Meios-tons", \.pc.s2, 41...60, neutral: 50); session.slider("Realces", \.pc.s3, 61...90, neutral: 75)
        }
    }
    private func graph(_ lut: [Float]) -> some View {
        Canvas { c, s in
            var g = Path()
            for i in 1..<4 { let t = CGFloat(i) / 4; g.move(to: CGPoint(x: t * s.width, y: 0)); g.addLine(to: CGPoint(x: t * s.width, y: s.height)); g.move(to: CGPoint(x: 0, y: t * s.height)); g.addLine(to: CGPoint(x: s.width, y: t * s.height)) }
            c.stroke(g, with: .color(palette.text.opacity(0.12)))
            guard lut.count > 1 else { return }
            var p = Path()
            for (i, v) in lut.enumerated() { let q = CGPoint(x: CGFloat(i) / CGFloat(lut.count - 1) * s.width, y: (1 - CGFloat(v)) * s.height); if i == 0 { p.move(to: q) } else { p.addLine(to: q) } }
            c.stroke(p, with: .color(color), lineWidth: 2)
        }.background(palette.deep, in: RoundedRectangle(cornerRadius: 8))
    }
    private var editor: some View {
        GeometryReader { geo in
            let s = geo.size, pts = session.s.curve(channel)
            ZStack(alignment: .topLeading) {
                graph(DevelopEngine.curveLUT(pts))
                ForEach(Array(pts.enumerated()), id: \.offset) { i, p in
                    Circle().fill(color).overlay(Circle().stroke(palette.background, lineWidth: 2)).frame(width: 16, height: 16).position(x: p.x * s.width, y: (1 - p.y) * s.height)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2, coordinateSpace: .local) { q in
                if let i = near(q, s), i > 0, i < pts.count - 1 { session.edit { var v = $0.curve(channel); v.remove(at: i); $0.setCurve(channel, v) } }
            }
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                var v = session.s.curve(channel)
                let x = min(1, max(0, g.location.x / s.width)), y = min(1, max(0, 1 - g.location.y / s.height))
                if active == nil {
                    session.gesture(true)
                    if let i = near(g.startLocation, s) { active = i } else if v.count < 14 {
                        let i = v.firstIndex { $0.x > x } ?? v.count
                        v.insert(CurvePoint(x, y), at: i); active = i
                    }
                }
                guard let i = active, v.indices.contains(i) else { return }
                if near(g.startLocation, s) == i, abs(g.translation.width) + abs(g.translation.height) < 3 { return }
                // Os pontos não trocam de ordem.
                v[i] = CurvePoint(min(i < v.count - 1 ? v[i + 1].x - 0.01 : 1, max(i > 0 ? v[i - 1].x + 0.01 : 0, x)), y)
                session.doc.state.develop.setCurve(channel, v)
            }.onEnded { _ in active = nil; session.gesture(false) })
        }.frame(height: 220).accessibilityLabel(Text("Curva de tons"))
    }
    private func near(_ q: CGPoint, _ s: CGSize) -> Int? {
        let d = session.s.curve(channel).enumerated().map { ($0.offset, hypot($0.element.x * s.width - q.x, (1 - $0.element.y) * s.height - q.y)) }
        return d.min { $0.1 < $1.1 }.flatMap { $0.1 < 24 ? $0.0 : nil }
    }
}

struct MixerPanel: View {
    @ObservedObject var session: EditorSession
    @State private var part = 0
    var body: some View {
        Toggle("Preto e branco", isOn: Binding { session.s.bwOn } set: { v in session.edit { $0.bwOn = v } })
        if session.s.bwOn { rows(\.bwMix, DevelopSettings.bwDefault) } else {
            ChoiceChips(options: [(0, "Matiz"), (1, "Saturação"), (2, "Luminância")], selection: $part)
            rows([\DevelopSettings.hslHue, \.hslSat, \.hslLum][part], DevelopSettings.zeros)
        }
    }
    private func rows(_ path: WritableKeyPath<DevelopSettings, [Double]>, _ neutral: [Double]) -> some View {
        ForEach(0..<8, id: \.self) { i in
            HStack(spacing: 10) {
                Circle().fill(Color(hex: DevelopSettings.bandColors[i])).frame(width: 18, height: 18).accessibilityHidden(true)
                AdjustSlider(DevelopSettings.bandNames[i], value: Binding { session.s[keyPath: path][i] } set: { session.doc.state.develop[keyPath: path][i] = $0 }, neutral: neutral[i]) { session.gesture($0) }
            }
        }
    }
}

struct GradePanel: View {
    @ObservedObject var session: EditorSession
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 14) {
            wheel("Sombras", \.shadows); wheel("Meios-tons", \.mids); wheel("Realces", \.highs); wheel("Global", \.global)
        }
        session.slider("Mesclagem", \.grade.blend, 0...100, neutral: 50); session.slider("Equilíbrio", \.grade.balance)
        Button("Redefinir") { session.edit { $0.grade = ColorGrade() } }.buttonStyle(.gcp).disabled(session.s.grade == ColorGrade())
    }
    private func wheel(_ t: String, _ k: WritableKeyPath<ColorGrade, GradeRegion>) -> some View {
        let path = (\DevelopSettings.grade).appending(path: k), g = session.s[keyPath: path]
        return VStack(spacing: 6) {
            Text(L(t)).font(.footnote.weight(.semibold))
            GradeWheel(region: g) { on, h, sat in
                if on { session.gesture(true); session.doc.state.develop[keyPath: path].h = h; session.doc.state.develop[keyPath: path].s = sat } else { session.gesture(false) }
            } clear: { session.edit { $0[keyPath: path].s = 0 } }
            .frame(height: 120)
            .accessibilityElement().accessibilityLabel(Text(L(t))).accessibilityValue(Text(verbatim: "\(Int(g.h))°, \(Int(g.s))%"))
            .accessibilityAdjustableAction { d in session.edit { $0[keyPath: path].s = max(0, min(100, $0[keyPath: path].s + (d == .increment ? 5 : -5))) } }
            session.slider("Luminância", path.appending(path: \.l))
        }
    }
}

private struct GradeWheel: View {
    let region: GradeRegion
    let change: (Bool, Double, Double) -> Void
    let clear: () -> Void
    private static let hues: [Color] = (0...12).map { i in let q = DevelopEngine.tint(Double(i) * 30); return Color(red: q[0], green: q[1], blue: q[2]) }
    var body: some View {
        GeometryReader { geo in
            let r: CGFloat = min(geo.size.width, geo.size.height) / 2
            let c = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            ZStack {
                disc(r).frame(width: 2 * r, height: 2 * r).position(c)
                Circle().stroke(.white, lineWidth: 3).frame(width: 18, height: 18).shadow(radius: 2).position(knob(c, r))
            }
            .contentShape(Circle())
            .onTapGesture(count: 2, perform: clear)
            .gesture(DragGesture(minimumDistance: 2).onChanged { drag($0.location, c, r) }.onEnded { _ in change(false, 0, 0) })
        }
    }
    private func disc(_ r: CGFloat) -> some View {
        Circle().fill(AngularGradient(colors: Self.hues, center: .center))
            .overlay(Circle().fill(RadialGradient(colors: [Color(white: 0.5), Color(white: 0.5).opacity(0)], center: .center, startRadius: 0, endRadius: r)))
    }
    private func knob(_ c: CGPoint, _ r: CGFloat) -> CGPoint {
        let a = region.h * .pi / 180, d = Double(r) * region.s / 100
        return CGPoint(x: Double(c.x) + cos(a) * d, y: Double(c.y) + sin(a) * d)
    }
    private func drag(_ p: CGPoint, _ c: CGPoint, _ r: CGFloat) {
        let dx = Double(p.x - c.x), dy = Double(p.y - c.y)
        var h = atan2(dy, dx) * 180 / .pi
        if h < 0 { h += 360 }
        change(true, h.rounded(), min(100, (hypot(dx, dy) / Double(r) * 100).rounded()))
    }
}

// MARK: Máscaras

struct MasksPanel: View {
    @ObservedObject var session: EditorSession
    @Environment(\.palette) private var palette
    static let kinds: [(MaskPart.Kind, String, String)] = [
        (.subject, "Assunto", "person.crop.rectangle"), (.sky, "Céu", "cloud.sun"), (.background, "Fundo", "rectangle.dashed"), (.people, "Pessoas", "person.2"), (.object, "Objeto", "cube"),
        (.brush, "Pincel", "paintbrush"), (.linear, "Gradiente linear", "square.tophalf.filled"), (.radial, "Gradiente radial", "circle.dashed"), (.luminance, "Faixa de luminância", "sun.max"), (.color, "Faixa de cor", "eyedropper"),
    ]
    var body: some View {
        if session.s.masks.isEmpty { Text("Escureça um céu, clareie um rosto: crie uma máscara e ajuste só aquela área.").font(.footnote).foregroundStyle(palette.dim) }
        Menu { items(nil, .add) } label: { Label("Criar nova máscara", systemImage: "plus") }.buttonStyle(.gcpPrimary)
        ForEach(session.s.masks) { m in
            HStack {
                Button { session.maskID = session.maskID == m.id ? nil : m.id; session.mode = .view } label: {
                    HStack { Image(systemName: session.maskID == m.id ? "chevron.down" : "chevron.right"); Text(m.name); Spacer() }.frame(minHeight: 40).contentShape(Rectangle())
                }.buttonStyle(.plain)
                Button { session.editMask(m.id) { $0.on.toggle() } } label: { Image(systemName: m.on ? "eye" : "eye.slash").frame(width: 40, height: 40) }.accessibilityLabel(Text("Mostrar ou ocultar o efeito"))
                Button { session.edit { d in d.masks.append({ var c = m; c.id = UUID(); c.parts = c.parts.map { var p = $0; p.id = UUID(); return p }; return c }()) } } label: { Image(systemName: "plus.square.on.square").frame(width: 40, height: 40) }.accessibilityLabel(Text("Duplicar"))
                Button(role: .destructive) { session.edit { $0.masks.removeAll { $0.id == m.id } }; if session.maskID == m.id { session.maskID = nil; session.mode = .view } } label: { Image(systemName: "trash").frame(width: 40, height: 40) }.accessibilityLabel(Text("Excluir"))
            }.buttonStyle(.borderless)
            if session.maskID == m.id { detail(m) }
        }
    }
    @ViewBuilder private func items(_ to: UUID?, _ mode: MaskPart.Mode) -> some View {
        ForEach(Self.kinds, id: \.0) { k in Button(L(k.1), systemImage: k.2) { session.addMask(k.0, to: to, mode: mode) } }
    }
    @ViewBuilder private func detail(_ m: LocalMask) -> some View {
        HStack {
            Menu("Somar") { items(m.id, .add) }.buttonStyle(.gcp)
            Menu("Subtrair") { items(m.id, .subtract) }.buttonStyle(.gcp)
            Menu("Cruzar") { items(m.id, .intersect) }.buttonStyle(.gcp)
        }
        Toggle("Sobreposição", isOn: $session.showMask)
        ForEach(m.parts) { p in part(m, p) }
        if m.parts.isEmpty || session.mode == .pick(.maskObject(m.id)) { hint("Toque no objeto que quer selecionar.") }
        Menu("Efeito") { ForEach(LocalMask.effects, id: \.name) { e in Button(L(e.name)) { session.editMask(m.id) { $0.adj = [:]; for (k, v) in e.values { $0[k] = v } } } } }.buttonStyle(.gcp)
        mask("Intensidade", m, 0...100, 100, get: { $0.amount }, set: { $0.amount = $1 })
        ForEach(LocalKey.allCases, id: \.self) { k in mask(k.label, m, -100...100, 0, get: { $0[k] }, set: { $0[k] = $1 }) }
    }
    private func hint(_ t: String) -> some View { Text(L(t)).font(.footnote).foregroundStyle(palette.accent) }
    private func mask(_ t: String, _ m: LocalMask, _ r: ClosedRange<Double>, _ neutral: Double, get: @escaping (LocalMask) -> Double, set: @escaping (inout LocalMask, Double) -> Void) -> some View {
        AdjustSlider(t, value: Binding { session.s.masks.first { $0.id == m.id }.map(get) ?? neutral } set: { v in if let i = session.s.masks.firstIndex(where: { $0.id == m.id }) { set(&session.doc.state.develop.masks[i], v) } }, range: r, neutral: neutral) { session.gesture($0) }
    }
    private func value(_ t: String, _ m: LocalMask, _ p: MaskPart, _ k: WritableKeyPath<MaskPart, Double>, _ r: ClosedRange<Double> = 0...100, _ neutral: Double) -> some View {
        AdjustSlider(t, value: Binding { session.s.masks.first { $0.id == m.id }?.parts.first { $0.id == p.id }?[keyPath: k] ?? neutral } set: { v in session.livePart(m.id, p.id) { $0[keyPath: k] = v } }, range: r, neutral: neutral) { session.gesture($0); if !$0 { session.updateOverlay() } }
    }
    @ViewBuilder private func part(_ m: LocalMask, _ p: MaskPart) -> some View {
        let kind = Self.kinds.first { $0.0 == p.kind }
        HStack {
            Image(systemName: kind?.2 ?? "circle"); Text(L(kind?.1 ?? "")).font(.subheadline)
            Spacer()
            Menu(L(p.mode == .add ? "Somar" : p.mode == .subtract ? "Subtrair" : "Cruzar")) {
                Button("Somar") { session.editPart(m.id, p.id) { $0.mode = .add } }; Button("Subtrair") { session.editPart(m.id, p.id) { $0.mode = .subtract } }; Button("Cruzar") { session.editPart(m.id, p.id) { $0.mode = .intersect } }
            }.frame(minHeight: 40)
            Button { session.editPart(m.id, p.id) { $0.invert.toggle() } } label: { Image(systemName: p.invert ? "circle.righthalf.filled.inverse" : "circle.righthalf.filled").frame(width: 40, height: 40) }.accessibilityLabel(Text("Inverter"))
            Button(role: .destructive) { session.editMask(m.id) { $0.parts.removeAll { $0.id == p.id } }; session.mode = .view } label: { Image(systemName: "xmark").frame(width: 40, height: 40) }.accessibilityLabel(Text("Excluir"))
        }.buttonStyle(.borderless)
        switch p.kind {
        case .brush:
            let on = session.mode == .maskBrush(m.id, p.id)
            HStack {
                PanelToggle("Pincel", icon: "paintbrush", on: on && !session.erasing) { session.erasing = false; session.mode = on && !session.erasing ? .view : .maskBrush(m.id, p.id) }
                PanelToggle("Apagar", icon: "eraser", on: on && session.erasing) { let was = on && session.erasing; session.erasing = true; session.mode = was ? .view : .maskBrush(m.id, p.id) }
            }
            if on { BrushSliders(session: session, soft: true) }
        case .linear: hint("Arraste as pontas do gradiente na foto.")
        case .radial: value("Difusão", m, p, \.feather, 0...100, 50)
        case .luminance: value("De", m, p, \.lo, 0...100, 60); value("Até", m, p, \.hi, 0...100, 100); value("Difusão", m, p, \.feather, 0...100, 30)
        case .color:
            let picking = session.mode == .pick(.maskColor(m.id, p.id))
            HStack {
                if let c = p.color, c.count > 2 { RoundedRectangle(cornerRadius: 6).fill(Color(red: c[0], green: c[1], blue: c[2])).frame(width: 40, height: 40) }
                PanelToggle(p.color == nil ? "Conta-gotas" : "Escolher outra cor", icon: "eyedropper", on: picking) { session.mode = picking ? .view : .pick(.maskColor(m.id, p.id)) }
            }
            if picking { hint("Toque na cor da foto que quer selecionar.") }
            value("Tolerância", m, p, \.tol, 0...100, 30); value("Difusão", m, p, \.feather, 0...100, 40)
        default: EmptyView()
        }
    }
}

struct BrushSliders: View {
    @ObservedObject var session: EditorSession
    var soft = false
    var body: some View {
        AdjustSlider("Tamanho do pincel", value: Binding { session.brushSize * 100 } set: { session.brushSize = $0 / 100 }, range: 0.5...40, step: 0.5, neutral: 8, format: { String(format: "%.1f%%", $0) })
        if soft { AdjustSlider("Suavidade", value: $session.brushFeather, range: 0...100, neutral: 50); AdjustSlider("Fluxo", value: $session.brushFlow, range: 5...100, neutral: 100) }
    }
}

// MARK: Filtros

struct FilterGrid: View {
    @ObservedObject var session: EditorSession
    let filters: [PhotoFilter]
    @Environment(\.palette) private var palette
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 10) {
            ForEach(filters) { f in
                let on = session.s.filterID == f.id || (f.id == "none" && session.s.filterID == nil)
                Button {
                    session.edit { $0.filterID = f.id == "none" ? nil : f.id; if session.s.filterID == nil { $0.filterStrength = 100 } }
                } label: {
                    VStack(spacing: 4) {
                        FilterThumb(session: session, id: f.id).frame(height: 72).clipShape(RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).stroke(on ? palette.accent : .clear, lineWidth: 3))
                        Text(L(f.name)).font(.caption2).lineLimit(2).multilineTextAlignment(.center).frame(minHeight: 28, alignment: .top)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(Text(L(f.name))).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}
private struct FilterThumb: View {
    let session: EditorSession
    let id: String
    @State private var image: CGImage?
    /// Miniatura: a foto como está, só trocando o filtro.
    private var base: DevelopSettings { var d = session.s; d.filterID = id == "none" ? nil : id; d.filterStrength = 100; d.masks = []; d.geometry.resizeW = nil; d.geometry.resizeH = nil; return d }
    var body: some View {
        Color.gray.opacity(0.2).overlay { if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } }.clipped()
            .task(id: base) {
                let b = base, u = session.url
                if image != nil { try? await Task.sleep(for: .milliseconds(500)) }
                if Task.isCancelled { return }
                if let i = try? await PhotoRenderer.apply(develop: b, to: u, maxPixel: 200) { image = i }
            }
    }
}
extension DevelopSettings: Hashable { func hash(into h: inout Hasher) { h.combine(filterID); h.combine(adjust.count); h.combine(edits.count) } }

struct FiltersPanel: View {
    @ObservedObject var session: EditorSession
    @AppStorage("filterGroup") private var group = "essential"
    @Environment(\.palette) private var palette
    var body: some View {
        PanelHeader("Filtros", "Toque para aplicar; a intensidade é ajustável.")
        FilterStrength(session: session)
        ChoiceChips(options: PhotoFilters.groups.filter { $0.id != "comic" }.map { ($0.id, $0.name) }, selection: $group)
        if let h = PhotoFilters.groups.first(where: { $0.id == group })?.hint, !h.isEmpty { Text(L(h)).font(.footnote).foregroundStyle(palette.dim) }
        FilterGrid(session: session, filters: PhotoFilters.table.filter { $0.group == group })
    }
}
struct FilterStrength: View {
    @ObservedObject var session: EditorSession
    var body: some View {
        if let f = PhotoFilters.filter(session.s.filterID) {
            HStack { Text(L(f.name)).font(.headline); Spacer(); Button("Tirar filtro", systemImage: "xmark") { session.edit { $0.filterID = nil; $0.filterStrength = 100 } }.buttonStyle(.gcp) }
            session.slider("Intensidade", \.filterStrength, 0...100, neutral: 100)
        }
    }
}
struct ComicPanel: View {
    @ObservedObject var session: EditorSession
    var body: some View {
        PanelHeader("HQ", "Transforme a foto em quadrinho e ponha balões.")
        FilterStrength(session: session)
        if PhotoFilters.filter(session.s.filterID)?.fx != nil {
            session.slider("Traço (contornos)", \.comicLines, 0...100, neutral: 50); session.slider("Retícula e textura", \.comicDots, 0...100, neutral: 50)
        }
        PanelSection("Filtros de quadrinhos") { FilterGrid(session: session, filters: PhotoFilters.comic) }
        PanelSection("Balões e letreiros de HQ") { StickersPanel(doc: session.doc) }
    }
}

// MARK: Cortar

struct CropPanel: View {
    @ObservedObject var session: EditorSession
    @State private var intent: CGRect?
    @State private var w = ""
    @State private var h = ""
    @State private var lock = true
    @FocusState private var typing: Bool
    var body: some View {
        PanelHeader("Cortar", "Arraste as alças na foto. O recorte pode ser refeito quando quiser.")
        PanelSection("Proporção") {
            ChoiceChips(options: CropMath.aspects.map { ($0.id, $0.name) }, selection: Binding { session.s.geometry.aspect ?? "free" } set: { id in
                geometry { g, s in g.aspect = id == "free" ? nil : id; g.crop = CropMath.fit(g, s); g.constrain(s) }
            })
        }
        PanelSection("Ângulo") {
            live("Endireitar", \.angle, -45...45, 0.1) { String(format: "%.1f°", $0) }
            Button("Endireitar automaticamente", systemImage: "level") { session.straighten() }.buttonStyle(.gcp)
        }
        PanelSection("Girar e espelhar") {
            HStack {
                icon("Girar à esquerda", "rotate.left") { $0.rotate(right: false) }; icon("Girar à direita", "rotate.right") { $0.rotate(right: true) }
                icon("Espelhar", "arrow.left.and.right.righttriangle.left.righttriangle.right") { $0.flip(horizontal: true) }; icon("Inverter", "arrow.up.and.down.righttriangle.up.righttriangle.down") { $0.flip(horizontal: false) }
            }
        }
        PanelSection("Perspectiva") { live("Vertical", \.perspV, -100...100, 1, nil); live("Horizontal", \.perspH, -100...100, 1, nil) }
        PanelSection("Redimensionar") {
            HStack {
                TextField("Largura", text: $w).focused($typing).keyboardType(.numberPad).onChange(of: w) { _, v in if typing, lock, let n = Double(v) { sync(n / ratio, &h) } }
                Text(verbatim: "×")
                TextField("Altura", text: $h).keyboardType(.numberPad)
                Text(verbatim: "px")
            }.textFieldStyle(.roundedBorder)
            Toggle("Manter proporção", isOn: $lock)
            HStack {
                Button("Aplicar") {
                    guard let a = Int(w), let b0 = Int(h), a > 0, b0 > 0 else { return }
                    let b = lock ? max(1, Int((Double(a) / ratio).rounded())) : b0
                    // Limite da textura da GPU.
                    guard max(a, b) <= 16384, a * b <= 120_000_000 else { Busy.shared.say(L("Tamanho grande demais para este aparelho.")); return }
                    geometry { g, _ in g.resizeW = a; g.resizeH = b }
                }.buttonStyle(.gcpPrimary)
                ForEach([25, 50, 200], id: \.self) { k in Button("\(k)%") { w = String(max(1, Int(natural.width) * k / 100)); h = String(max(1, Int(natural.height) * k / 100)) }.buttonStyle(.gcp) }
            }
        }
        .onAppear(perform: fill).onChange(of: session.s.geometry) { _, _ in if !typing { fill() } }
        Button("Restaurar recorte", systemImage: "arrow.counterclockwise") { geometry { g, _ in g = PhotoGeometry() } }.buttonStyle(.gcp).disabled(session.s.geometry.isIdentity)
    }
    private var natural: CGSize { var g = session.s.geometry; g.resizeW = nil; g.resizeH = nil; return session.info.map { g.output($0.size) } ?? CGSize(width: 1, height: 1) }
    private var ratio: Double { Double(natural.width / max(1, natural.height)) }
    private func sync(_ v: Double, _ s: inout String) { s = String(max(1, Int(v.rounded()))) }
    private func fill() { let o = session.info.map { session.s.geometry.output($0.size) } ?? .zero; w = String(Int(o.width)); h = String(Int(o.height)) }
    private func geometry(_ f: @escaping (inout PhotoGeometry, CGSize) -> Void) { if let i = session.info { session.edit { f(&$0.geometry, i.size) } } }
    private func icon(_ t: String, _ i: String, _ f: @escaping (inout PhotoGeometry) -> Void) -> some View {
        Button { geometry { g, s in f(&g); g.constrain(s) } } label: { Image(systemName: i).frame(maxWidth: .infinity) }.buttonStyle(.gcp).accessibilityLabel(Text(L(t)))
    }
    private func live(_ t: String, _ k: WritableKeyPath<PhotoGeometry, Double>, _ r: ClosedRange<Double>, _ step: Double, _ f: ((Double) -> String)?) -> some View {
        AdjustSlider(t, value: Binding { session.s.geometry[keyPath: k] } set: { v in
            guard let i = session.info else { return }
            // Parte sempre do recorte de antes do gesto: voltar o ângulo devolve a área.
            var g = session.s.geometry; g[keyPath: k] = v; g.crop = intent ?? g.crop; g.resizeW = nil; g.resizeH = nil; g.constrain(i.size)
            session.doc.state.develop.geometry = g
        }, range: r, step: step, format: f) { on in intent = on ? session.s.geometry.crop : nil; session.gesture(on) }
    }
}

// MARK: Vinheta

struct VignettePanel: View {
    @ObservedObject var session: EditorSession
    private var v: VignetteConfig { session.s.vig ?? VignetteConfig() }
    var body: some View {
        PanelHeader("Vinheta", "Escurece, clareia, pinta ou desfoca as bordas.")
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
            ForEach(VignetteConfig.presets, id: \.id) { p in
                Button { session.edit { $0[.vignette] = p.amount; $0.vig = p.config } } label: { Text(L(p.name)).frame(maxWidth: .infinity) }.buttonStyle(GCPButtonStyle(primary: session.s[.vignette] == p.amount && v == p.config))
            }
        }
        AdjustSlider("Quantidade", value: session.adjust(.vignette)) { session.gesture($0) }
        PanelSection("Estilo") { ChoiceChips(options: [(VignetteConfig.Style.highlight, "Realces"), (.color, "Cor"), (.paint, "Pintura"), (.blur, "Desfoque")], selection: choice(\.style)) }
        PanelSection("Forma") { ChoiceChips(options: [(VignetteConfig.Shape.oval, "Oval"), (.circle, "Círculo"), (.rect, "Retângulo"), (.hbars, "Faixas horizontais"), (.vbars, "Faixas verticais")], selection: choice(\.shape)) }
        value("Ponto médio", \.mid, 0...100, 50); value("Arredondamento", \.round, -100...100, 0); value("Suavidade", \.feather, 0...100, 50)
        value("Proteger luzes", \.high, 0...100, 0); value("Ângulo", \.angle, -90...90, 0)
        if v.style == .paint { ColorPicker("Cor", selection: session.hexBinding({ v.color }) { c in var n = v; n.color = c; session.edit { $0.vig = n } }, supportsOpacity: false) }
        Toggle("Inverter (afeta o centro)", isOn: choice(\.invert))
        Text("Arraste o ponto na foto; dois toques centralizam.").font(.footnote)
        Button("Restaurar vinheta") { session.edit { $0.vig = nil; $0[.vignette] = 0 } }.buttonStyle(.gcp)
    }
    private func choice<T>(_ k: WritableKeyPath<VignetteConfig, T>) -> Binding<T> { Binding { v[keyPath: k] } set: { n in var c = v; c[keyPath: k] = n; session.edit { $0.vig = c } } }
    private func value(_ t: String, _ k: WritableKeyPath<VignetteConfig, Double>, _ r: ClosedRange<Double>, _ n: Double) -> some View {
        AdjustSlider(t, value: Binding { v[keyPath: k] } set: { x in var c = v; c[keyPath: k] = x; session.doc.state.develop.vig = c }, range: r, neutral: n) { session.gesture($0) }
    }
}

// MARK: Lente

struct LensPanel: View {
    @ObservedObject var session: EditorSession
    @ObservedObject private var custom = Self.store
    static let store = JSONStore<[LensProfile]>("lens-profiles.json", default: [])
    @State private var db: LensDatabase?
    @State private var info = PhotoCameraInfo()
    @State private var query = ""
    @State private var cameras: [LensCamera] = []
    @State private var lenses: [LensProfile] = []
    @State private var compatible = true
    @State private var importing = false
    @Environment(\.palette) private var palette
    private var l: LensSettings { session.s.lens ?? LensSettings() }
    var body: some View {
        PanelHeader("Correções de lente", info.summary.isEmpty ? "A foto não informa câmera nem lente: escolha abaixo." : L("Dados da foto: {0}", info.summary))
        if let db {
            HStack {
                Button { auto(db) } label: { Label("Corrigir automaticamente", systemImage: "wand.and.stars").frame(maxWidth: .infinity) }.buttonStyle(.gcpPrimary)
                Button("Importar perfil") { importing = true }.buttonStyle(.gcp)
            }
            PanelSection("Perfil") {
                if let c = l.camera { HStack { Text(verbatim: c.maker + " " + c.model).font(.subheadline); Spacer(); Button { set { $0.camera = nil; $0.camCrop = $0.profile?.crop ?? 0 } } label: { Image(systemName: "xmark").frame(width: 40, height: 40) }.buttonStyle(.borderless).accessibilityLabel(Text("Tirar a câmera")) }; Text(L("Montagem {0} · fator de corte {1}", c.mount, String(format: "%.2f", c.crop))).font(.footnote).foregroundStyle(palette.dim) }
                if let p = l.profile {
                    Text(L("Perfil aplicado: {0}", p.maker + " " + p.model)).font(.subheadline)
                    Text(L("Este perfil corrige: {0}.", [p.dist.isEmpty ? nil : L("Distorção"), p.vig.isEmpty ? nil : L("Vinheta da lente"), p.tca.isEmpty ? nil : L("Aberração cromática")].compactMap { $0 }.joined(separator: ", "))).font(.footnote).foregroundStyle(palette.dim)
                    if p.fmax > p.fmin { value("Distância focal", \.focal, p.fmin...p.fmax, info.focal > 0 ? info.focal : p.fmin, 1) { "\(Int($0)) mm" } }
                    value("Abertura", \.aperture, 0.9...32, info.aperture > 0 ? info.aperture : 4, 0.1) { String(format: "f/%.1f", $0) }
                    if !p.dist.isEmpty { value("Distorção", \.profDist, 0...200, 100) }; if !p.vig.isEmpty { value("Vinheta da lente", \.profVig, 0...200, 100) }; if !p.tca.isEmpty { value("Aberração cromática", \.profCA, 0...200, 100) }
                    Button("Tirar o perfil") { set { $0.profile = nil } }.buttonStyle(.gcp)
                }
                TextField("Buscar câmera ou lente (ex.: sony 24-70)", text: $query).textFieldStyle(.roundedBorder).autocorrectionDisabled()
                if let c = l.camera { Toggle("Só lentes da montagem da câmera", isOn: $compatible).disabled(c.mount.isEmpty) }
                ForEach(Array(cameras.enumerated()), id: \.offset) { _, c in row(c.maker + " " + c.model, "camera") { set { $0.camera = c; $0.camCrop = c.crop } } }
                ForEach(Array(lenses.enumerated()), id: \.offset) { _, p in row(p.maker + " " + p.model, "camera.aperture") {
                    let q = db.calibration(p, camera: l.camera)
                    set { $0.profile = q; if $0.camCrop == 0 { $0.camCrop = q.crop }; $0.focal = min(max(info.focal > 0 ? info.focal : q.fmin, q.fmin), max(q.fmin, q.fmax)); if $0.aperture == 0 { $0.aperture = info.aperture } }
                } }
                if query.count > 1, cameras.isEmpty, lenses.isEmpty { Text("Nada encontrado.").font(.footnote) }
                Text(L("{0} câmeras e {1} perfis de lente.", db.cameras.count, db.lenses.count + custom.value.count)).font(.footnote).foregroundStyle(palette.dim)
            }
        } else { ProgressView("Carregando a lista de câmeras e lentes…") }
        PanelSection("À mão") {
            value("Distorção (+ tira barril)", \.distortion); value("Vinheta da lente (+ clareia cantos)", \.vignette); value("Ponto médio", \.vigMid, 0...100, 50)
            value("Aberração vermelho/ciano", \.caRed); value("Aberração azul/amarelo", \.caBlue); value("Remover franja roxa", \.fringePurple, 0...100); value("Remover franja verde", \.fringeGreen, 0...100)
            Toggle("Ajustar escala sozinho", isOn: Binding { l.autoScale } set: { v in set { $0.autoScale = v } }); value("Escala", \.scale, 50...150, 100)
        }
        Button("Restaurar lente") { session.edit { $0.lens = nil } }.buttonStyle(.gcp).disabled(session.s.lens == nil)
            .task {
                let u = session.url
                let r = try? await PhotoRenderer.work { (try LensDatabase.shared(), PhotoCameraInfo.read(u)) }
                if let r { db = r.0; info = r.1 } else { session.library.error = L("O banco de lentes não pôde ser aberto.") }
            }
            .task(id: "\(query)|\(compatible)|\(l.camera?.model ?? "")") { await search() }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.xml, UTType(filenameExtension: "lcp") ?? .data, .data], allowsMultipleSelection: true) { r in
                do { try add(r.get()) } catch { session.library.error = error.localizedDescription }
            }
    }
    private func add(_ urls: [URL]) throws {
        var n = 0
        for u in urls {
            let ok = u.startAccessingSecurityScopedResource(); defer { if ok { u.stopAccessingSecurityScopedResource() } }
            let p = LensDatabase.importProfiles(try Data(contentsOf: u), isLCP: u.pathExtension.lowercased() == "lcp")
            if p.isEmpty { session.library.error = L("O arquivo {0} não tem um perfil de lente que eu reconheça.", u.lastPathComponent); continue }
            for q in p { custom.value.removeAll { $0.maker == q.maker && $0.model == q.model && $0.crop == q.crop }; custom.value.append(q); n += 1 }
            if urls.count == 1, let f = p.first { set { $0.profile = f; if $0.camCrop == 0 { $0.camCrop = f.crop }; $0.focal = info.focal > 0 ? info.focal : f.fmin; $0.aperture = info.aperture } }
        }
        if n > 0 { Busy.shared.say(L("Perfis importados: {0}", n)) }
    }
    private func search() async {
        guard let db, query.trimmingCharacters(in: .whitespaces).count > 1 else { cameras = []; lenses = []; return }
        try? await Task.sleep(for: .milliseconds(200)); if Task.isCancelled { return }
        let q = query, mine = custom.value, mount = compatible ? l.camera?.mount ?? "" : ""
        let r = try? await PhotoRenderer.work { () -> ([LensCamera], [LensProfile]) in
            let ok = mount.isEmpty ? nil : db.compatible(mount)
            let list = mine + db.lenses.filter { p in ok.map { m in p.mounts.contains { m.contains($0) } } ?? true }
            var seen = Set<String>(), L: [LensProfile] = []
            for p in LensDatabase.search(list, q, max: 60, name: { $0.maker + " " + $0.model }) where seen.insert(p.maker + p.model).inserted { L.append(p) }
            return (LensDatabase.search(db.cameras, q, max: 8) { $0.maker + " " + $0.model }, Array(L.prefix(25)))
        }
        if !Task.isCancelled, let r { cameras = r.0; lenses = r.1 }
    }
    private func auto(_ db: LensDatabase) {
        let r = db.detect(info)
        set { let old = $0; $0 = r.settings; $0.distortion = old.distortion; $0.vignette = old.vignette; $0.vigMid = old.vigMid; $0.caRed = old.caRed; $0.caBlue = old.caBlue; $0.fringePurple = old.fringePurple; $0.fringeGreen = old.fringeGreen }
        Busy.shared.say(r.found ? L("Perfil aplicado: {0}", r.settings.profile?.model ?? "") : L("Não achei o perfil desta lente. Busque pelo nome."))
    }
    private func set(_ f: (inout LensSettings) -> Void) { var n = l; f(&n); session.edit { $0.lens = n } }
    private func row(_ t: String, _ i: String, _ f: @escaping () -> Void) -> some View {
        Button { f(); query = "" } label: { Label(t, systemImage: i).font(.subheadline).frame(maxWidth: .infinity, minHeight: 40, alignment: .leading).contentShape(Rectangle()) }.buttonStyle(.plain)
    }
    private func value(_ t: String, _ k: WritableKeyPath<LensSettings, Double>, _ r: ClosedRange<Double> = -100...100, _ n: Double = 0, _ step: Double = 1, _ f: ((Double) -> String)? = nil) -> some View {
        AdjustSlider(t, value: Binding { l[keyPath: k] } set: { x in var c = l; c[keyPath: k] = x; session.doc.state.develop.lens = c }, range: r, step: step, neutral: n, format: f) { session.gesture($0) }
    }
}
