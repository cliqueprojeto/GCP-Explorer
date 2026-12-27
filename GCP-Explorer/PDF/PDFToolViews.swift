import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct PDFToolsPage: View {
    @ObservedObject private var ex = Explorer.shared
    @ObservedObject private var hidden = HiddenTools.shared
    @Environment(\.palette) private var p
    @State private var scanning = false
    private let groups: [(String, [PDFTool])] = [("Organizar", [.merge, .split, .compress, .rotate, .numbers, .watermark]), ("Converter", [.images, .office, .toImages, .toWord, .toText, .ocr]), ("Proteger", [.protect, .unlock, .flatten])]
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Button { ex.screen = .scan(ex.output) } label: {
                    HStack(spacing: 16) {
                        Image(systemName: "doc.viewfinder").font(.system(size: 34, weight: .medium))
                        VStack(alignment: .leading, spacing: 3) { Text("Digitalizar documento").font(.title3.bold()); Text("Câmera, recorte automático e texto pesquisável").font(.subheadline).opacity(0.85) }
                        Spacer(); Image(systemName: "chevron.right").font(.headline)
                    }
                    .padding(20).foregroundStyle(.white).background(LinearGradient(colors: [Color(hex: 0xff5a52), Color(hex: 0xb83280)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 20))
                }.buttonStyle(PressStyle())
                section("Editar e assinar", ["pdf.edit", "annotate", "sign", "cert", "cert.check"].compactMap { i in QuickTool.visible.first { $0.id == i } }.map { t in Card(id: t.id, title: t.title, hint: Self.hints[t.id] ?? "", icon: t.icon, color: Color(hex: t.color)) { t.run([]) } })
                ForEach(groups, id: \.0) { g in section(g.0, g.1.filter { hidden.shows("pdf." + $0.rawValue) }.map { t in Card(id: t.id, title: t.title, hint: t.hint, icon: t.icon, color: FileKind.pdf.color) { ex.sheet = .pdfTool(t, []) } }) }
            }.padding(20)
        }.background(p.background).navigationTitle("Ferramentas de PDF")
    }
    private struct Card: Identifiable { let id: String, title: String, hint: String, icon: String, color: Color, run: () -> Void }
    private static let hints = ["pdf.edit": "Muda o texto e as imagens originais da página", "annotate": "Caneta, marcador, notas e texto por cima", "sign": "Desenhe ou use uma assinatura salva", "cert": "Certificado .pfx ou .p12, com validade jurídica", "cert.check": "Mostra quem assinou e se o arquivo mudou"]
    @ViewBuilder private func section(_ name: String, _ l: [Card]) -> some View {
        if !l.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(L(name)).font(.headline)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 12)], spacing: 12) {
                    ForEach(l) { t in
                        Button(action: t.run) {
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: t.icon).font(.title3).foregroundStyle(t.color).frame(width: 40, height: 40).background(t.color.opacity(0.13), in: RoundedRectangle(cornerRadius: 11))
                                VStack(alignment: .leading, spacing: 3) { Text(L(t.title)).font(.subheadline.weight(.semibold)); Text(L(t.hint)).font(.caption).foregroundStyle(p.dim).multilineTextAlignment(.leading) }
                                Spacer(minLength: 0)
                            }.padding(14).frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading).background(p.surface, in: RoundedRectangle(cornerRadius: 16))
                        }.buttonStyle(PressStyle())
                    }
                }
            }
        }
    }
}

/// Escolha de arquivos, opções e resultado de uma ferramenta.
struct PDFToolSheet: View {
    let tool: PDFTool
    @State var files: [URL]
    @State private var o = PDFOptions()
    @State private var picking = false
    @State private var target = Explorer.shared.output
    @State private var working = false
    @State private var progress = 0.0
    @State private var error: String?
    @State private var job: Task<Void, Never>?
    @State private var held: [URL] = []
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var p

    init(tool: PDFTool, files: [URL]) { self.tool = tool; _files = State(initialValue: files.filter { tool.accepts($0.pathExtension.lowercased()) }) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(files, id: \.self) { u in Label(u.lastPathComponent, systemImage: FileKind.of(u.pathExtension.lowercased()).icon).lineLimit(1) }
                        .onMove { files.move(fromOffsets: $0, toOffset: $1) }.onDelete { files.remove(atOffsets: $0) }
                    Button(files.isEmpty ? "Escolher arquivos" : tool.many ? "Adicionar arquivos" : "Trocar arquivo", systemImage: "plus") { picking = true }
                } header: { Text("Arquivos") } footer: { if tool == .merge || tool == .images, files.count > 1 { Text("Arraste para mudar a ordem.") } }
                options
                Section("Salvar em") {
                    Button { } label: { Label(place, systemImage: Places.shared.icon(target.source)).foregroundStyle(p.text) }.disabled(true)
                }
                if let error { Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) } }
                if working { Section { ProgressView(value: progress) { Text("Processando…") } } }
            }
            .gcpForm().environment(\.editMode, .constant(tool == .merge || tool == .images ? .active : .inactive))
            .navigationTitle(L(tool.title)).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { job?.cancel(); dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Executar") { run() }.bold().disabled(working || files.isEmpty) }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: tool.types, allowsMultipleSelection: tool.many) { r in
                switch r {
                case .success(let u): held += u.filter { $0.startAccessingSecurityScopedResource() }; if tool.many { files += u.filter { !files.contains($0) } } else { files = u }
                case .failure(let e): error = e.localizedDescription
                }
            }
        }
        .interactiveDismissDisabled(working)
        .onDisappear { job?.cancel(); held.forEach { $0.stopAccessingSecurityScopedResource() } }
    }
    private var place: String { let t = Places.shared.title(target.source); return target.path.isEmpty ? t : t + " › " + target.name }

    @ViewBuilder private var options: some View {
        switch tool {
        case .split:
            Section { Toggle("Uma página por arquivo", isOn: $o.everyPage); if !o.everyPage { TextField("Páginas", text: $o.ranges, prompt: Text(verbatim: "1-3, 5, 8-")).keyboardType(.numbersAndPunctuation) } } footer: { if !o.everyPage { Text("Cada intervalo vira um arquivo.") } }
        case .compress: Section("Qualidade") { Picker("Qualidade", selection: $o.quality) { Text("Menor").tag(0); Text("Equilibrada").tag(1); Text("Alta").tag(2) }.pickerStyle(.segmented) }
        case .images: Section { Toggle("Página A4 com margem", isOn: $o.a4) }
        case .toImages: Section("Imagem") { Picker("Formato", selection: $o.png) { Text(verbatim: "JPG").tag(false); Text(verbatim: "PNG").tag(true) }.pickerStyle(.segmented); Picker("Resolução", selection: $o.dpi) { ForEach([96.0, 150, 220, 300], id: \.self) { Text(verbatim: "\(Int($0)) dpi").tag($0) } } }
        case .protect: Section { SecureField("Nova senha", text: $o.password).textContentType(.newPassword) } footer: { Text("Guarde a senha: sem ela o arquivo não abre.") }
        case .unlock: Section { SecureField("Senha atual", text: $o.current) }
        case .watermark: Section { TextField("Texto da marca-d’água", text: $o.text) }
        case .numbers: Section { Toggle("Mostrar o total de páginas", isOn: $o.total) }
        case .rotate: Section { Picker("Girar", selection: $o.angle) { Text("90° à direita").tag(90); Text("180°").tag(180); Text("90° à esquerda").tag(-90) }.pickerStyle(.segmented) }
        default: EmptyView()
        }
    }
    private func run() {
        working = true; progress = 0; error = nil
        job = Task {
            do {
                let d = try TempFolder.make(); defer { try? FileManager.default.removeItem(at: d) }
                let out = try await PDFEngine.run(tool, files, o, in: d) { v in Task { @MainActor in progress = max(progress, v) } }
                try await Transfers.store(out, to: target)
                Busy.shared.say(out.count == 1 ? L("Salvo: {0}", out[0].lastPathComponent) : L("{0} arquivos salvos", out.count))
                dismiss()
            } catch is CancellationError {} catch { self.error = error.localizedDescription }
            working = false
        }
    }
}
struct PressStyle: ButtonStyle {
    func makeBody(configuration c: Configuration) -> some View { c.label.scaleEffect(c.isPressed ? 0.97 : 1).opacity(c.isPressed ? 0.85 : 1).animation(.snappy(duration: 0.15), value: c.isPressed).contentShape(Rectangle()).hoverEffect(.lift) }
}
