import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct QRCodeView: View {
    @ObservedObject var library: MediaLibrary
    /// Presente quando aberto pelo editor: põe o código como camada.
    var onInsert: ((CGImage) -> Void)? = nil
    @AppStorage("qr.kind") private var kind: QRKind = .url
    @State private var fields: [String: String] = [:]
    @State private var style = QRStyle()
    @AppStorage("qr.size") private var size = 1024
    @State private var preview: UIImage?
    @State private var info = ""
    @State private var failure: String?
    @State private var logo: PhotosPickerItem?
    @State private var share: SharePayload?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var p
    @Environment(\.roomy) private var roomy

    private var payload: String { kind.payload(fields) }
    var body: some View {
        Group {
            if roomy {
                HStack(spacing: 0) { VStack { code; actions }.frame(maxWidth: .infinity).padding(); ScrollView { form.padding() }.frame(width: 380).background(p.panel) }
            } else { ScrollView { VStack(spacing: 14) { code; actions; form }.padding() } }
        }
        .background(p.background).navigationTitle("QR Code").navigationBarTitleDisplayMode(.inline)
        .toolbar { if onInsert != nil { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } } }
        .task(id: payload + "\(style)") { await draw() }
        .onAppear { if let d = UserDefaults.standard.data(forKey: "qr.style"), let s = try? JSONDecoder().decode(QRStyle.self, from: d) { style = s } }
        .onChange(of: style) { var s = style; s.caption = ""; UserDefaults.standard.set(try? JSONEncoder().encode(s), forKey: "qr.style") }
        .onChange(of: logo) { pickLogo() }
        .sheet(item: $share) { ShareSheet(items: $0.urls) }
        .busyOverlay()
    }
    private func draw() async {
        let text = payload, st = style
        if text.isEmpty { preview = nil; info = ""; failure = nil; return }
        let r = await Task.detached { () -> Result<(CGImage?, Int), Error> in Result { let a = try QRArt(text, style: st); return (a.image(900), a.matrix.version) } }.value
        if Task.isCancelled { return }
        switch r {
        case .success(let (im, v)): preview = im.map { UIImage(cgImage: $0) }; info = "\(L("versão")) \(v) · \(text.count) \(L("caracteres"))"; failure = nil
        case .failure(let e): preview = nil; info = ""; failure = e.localizedDescription
        }
    }
    private var code: some View {
        VStack(spacing: 8) {
            if let preview {
                Image(uiImage: preview).resizable().interpolation(.high).scaledToFit().frame(maxWidth: 420).accessibilityLabel(Text("QR Code"))
            } else {
                Text(failure ?? L("Preencha os campos para ver o código.")).foregroundStyle(p.dim).multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: 220)
            }
            Text(verbatim: info).font(.caption).foregroundStyle(p.dim)
            if preview != nil { ForEach(style.warnings, id: \.self) { w in Label(L(w), systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) } }
        }
    }
    private var actions: some View {
        ViewThatFits {
            HStack(spacing: 8) { buttons }
            VStack(spacing: 8) { buttons }
        }.disabled(preview == nil)
    }
    @ViewBuilder private var buttons: some View {
        if onInsert != nil { Button { insert() } label: { Label("Inserir na imagem", systemImage: "photo.badge.plus") }.buttonStyle(.gcpPrimary) }
        Button { save() } label: { Label("Salvar na biblioteca", systemImage: "square.and.arrow.down") }.buttonStyle(.gcp)
        Menu {
            ForEach(["PNG", "JPG", "SVG", "PDF"], id: \.self) { f in Button { export(f) } label: { Text(verbatim: f) } }
        } label: { Label("Compartilhar", systemImage: "square.and.arrow.up") }.buttonStyle(.gcp)
    }
    private func file(_ format: String) throws -> URL {
        let art = try QRArt(payload, style: style)
        let data: Data
        switch format {
        case "SVG": data = Data(art.svg(size).utf8)
        case "PDF": data = try art.pdf()
        default:
            guard let im = art.image(size) else { throw MediaFailure.noExport }
            data = try CreateImageIO.data(format == "JPG" ? CreateImageIO.onBackground(im, style.background ?? "#ffffff") : im, type: format == "JPG" ? .jpeg : .png)
        }
        let u = try CreateImageIO.temp("QR Code \(CreateImageIO.stamp()).\(format.lowercased())")
        try data.write(to: u); return u
    }
    private func export(_ f: String) { do { share = SharePayload(urls: [try file(f)]) } catch { library.error = error.localizedDescription } }
    private func save() {
        do { let u = try file("PNG"); _ = try library.addExport(u, name: u.deletingPathExtension().lastPathComponent, from: nil); Busy.shared.say(L("Salvo na biblioteca")) } catch { library.error = error.localizedDescription }
    }
    private func insert() {
        do { if let im = try QRArt(payload, style: style).image(size) { onInsert?(im); dismiss() } } catch { library.error = error.localizedDescription }
    }
    private func pickLogo() {
        guard let item = logo else { return }
        logo = nil
        Task {
            do {
                guard let d = try await item.loadTransferable(type: Data.self) else { throw MediaFailure.noImage }
                style.logo = try LayerAssets.importImage(d).id
            } catch { library.error = error.localizedDescription }
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelSection("Tipo de conteúdo") {
                ChoiceChips(options: QRKind.allCases.map { ($0, $0.title) }, selection: $kind)
                ForEach(kind.fields) { field($0) }
            }
            PanelSection("Visual") { look }
            PanelSection("Logotipo no centro") {
                HStack {
                    PhotosPicker(selection: $logo, matching: .images) { Label("Escolher imagem", systemImage: "photo") }.buttonStyle(.gcp)
                    if let id = style.logo { AssetThumb(id: id).frame(width: 40, height: 40); IconButton("Remover", "xmark") { style.logo = nil } }
                }
                Text("Com logotipo, a correção sobe para a máxima automaticamente.").font(.caption).foregroundStyle(p.dim)
            }
            PanelSection("Texto embaixo") { TextField(L("ex.: Aponte a câmera"), text: $style.caption).textFieldStyle(.roundedBorder) }
            PanelSection("Tamanho") {
                ChoiceChips(options: [512, 1024, 2048, 4096].map { ($0, "\($0) px") }, selection: $size)
                Text("SVG e PDF são vetores: servem para gráfica em qualquer tamanho.").font(.caption).foregroundStyle(p.dim)
            }
        }
    }
    @ViewBuilder private var look: some View {
        Text("Módulos").font(.subheadline)
        ChoiceChips(options: QRStyle.Dots.allCases.map { ($0, $0.title) }, selection: $style.dots)
        Text("Cantos").font(.subheadline)
        ChoiceChips(options: QRStyle.Eyes.allCases.map { ($0, $0.title) }, selection: $style.eyes)
        ColorRow(title: "Cor", color: $style.color)
        OptionalColorRow(title: "Degradê até", color: $style.gradient, initial: "#0a84ff")
        OptionalColorRow(title: "Cor dos cantos", color: $style.eyeColor, initial: "#d62828")
        Toggle("Fundo transparente", isOn: Binding(get: { style.background == nil }, set: { style.background = $0 ? nil : "#ffffff" })).font(.subheadline)
        if style.background != nil { ColorRow(title: "Fundo", color: Binding(get: { style.background ?? "#ffffff" }, set: { style.background = $0 })) }
        AdjustSlider("Margem (módulos)", value: $style.margin, range: 0...10, neutral: 4, format: { String(Int($0)) })
        if style.logo == nil {
            Text("Correção de erros").font(.subheadline)
            ChoiceChips(options: QRMatrix.Level.allCases.map { ($0, $0.title) }, selection: $style.level)
            Text("Mais correção aguenta sujeira, dobra e logotipo, mas o código fica mais denso.").font(.caption).foregroundStyle(p.dim)
        }
    }
    private func value(_ k: String) -> Binding<String> { Binding(get: { fields[k] ?? "" }, set: { fields[k] = $0 }) }
    @ViewBuilder private func field(_ f: QRKind.Field) -> some View {
        switch f.input {
        case .bool: Toggle(L(f.title), isOn: Binding(get: { fields[f.id] == "1" }, set: { fields[f.id] = $0 ? "1" : "" })).font(.subheadline)
        case .security:
            Text(L(f.title)).font(.subheadline)
            ChoiceChips(options: [("WPA", "WPA/WPA2/WPA3"), ("WEP", "WEP"), ("nopass", "Sem senha")], selection: Binding(get: { fields[f.id] ?? "WPA" }, set: { fields[f.id] = $0 }))
        case .date: QRDateField(title: f.title, text: value(f.id))
        case .area:
            Text(L(f.title)).font(.subheadline)
            TextField(L(f.title), text: value(f.id), axis: .vertical).lineLimit(3...8).textFieldStyle(.roundedBorder)
        default:
            VStack(alignment: .leading, spacing: 4) {
                Text(L(f.title)).font(.subheadline)
                TextField(L(f.hint.isEmpty ? f.title : f.hint), text: value(f.id)).textFieldStyle(.roundedBorder)
                    .keyboardType(f.input == .url ? .URL : f.input == .email ? .emailAddress : f.input == .phone ? .phonePad : f.input == .number ? .numbersAndPunctuation : .default)
                    .textInputAutocapitalization(f.input == .text ? .sentences : .never).autocorrectionDisabled(f.input != .text || f.id == "pix_key" || f.id == "password" || f.id == "ssid")
            }
        }
    }
}
private struct QRDateField: View {
    let title: String
    @Binding var text: String
    @State private var date = Date()
    var body: some View {
        HStack {
            Toggle(L(title), isOn: Binding(get: { !text.isEmpty }, set: { text = $0 ? Self.format(date) : "" })).font(.subheadline)
            if !text.isEmpty { DatePicker(L(title), selection: $date).labelsHidden().onChange(of: date) { text = Self.format(date) } }
        }
    }
    static func format(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd'T'HHmmss"
        return f.string(from: d)
    }
}
