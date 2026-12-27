import PencilKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Assinaturas e rubricas desenhadas ou importadas, guardadas só neste aparelho.
@MainActor
final class SignatureBank: ObservableObject {
    struct Item: Identifiable { let id: String, initials: Bool, image: UIImage }
    static let shared = SignatureBank()
    @Published private(set) var items: [Item] = []
    private let dir: URL = { let u = URL.applicationSupportDirectory.appendingPathComponent("Assinaturas", isDirectory: true); try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }()
    init() {
        let old = URL.applicationSupportDirectory.appendingPathComponent("assinatura.png"); if FileManager.default.fileExists(atPath: old.path) { try? FileManager.default.moveItem(at: old, to: dir.appendingPathComponent("a-0.png")) }
        reload()
    }
    func reload() { items = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "png" }.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { u in (try? Data(contentsOf: u)).flatMap { UIImage(data: $0, scale: 2) }.map { Item(id: u.lastPathComponent, initials: u.lastPathComponent.hasPrefix("r"), image: $0) } } }
    func add(_ im: UIImage, initials: Bool) throws {
        guard let d = im.pngData() else { throw CocoaError(.fileWriteUnknown) }
        try d.write(to: dir.appendingPathComponent("\(initials ? "r" : "a")-\(Int(Date().timeIntervalSince1970 * 1000)).png"), options: [.atomic, .completeFileProtection]); reload()
    }
    func remove(_ i: Item) { try? FileManager.default.removeItem(at: dir.appendingPathComponent(i.id)); reload() }
    /// Foto de assinatura no papel: o fundo claro vira transparente e a sobra é cortada.
    nonisolated static func clean(_ im: UIImage) -> UIImage? {
        let top = max(im.size.width, im.size.height) * im.scale, s = min(1, 1400 / max(1, top)), w = Int(im.size.width * im.scale * s), h = Int(im.size.height * im.scale * s); guard w > 4, h > 4 else { return nil }
        let r = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }()).image { _ in im.draw(in: CGRect(x: 0, y: 0, width: w, height: h)) }
        guard let cg = r.cgImage else { return nil }; var b = [UInt8](repeating: 0, count: w * h * 4)
        func context(_ p: UnsafeMutableRawPointer?) -> CGContext? { CGContext(data: p, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) }
        return b.withUnsafeMutableBytes { p -> UIImage? in
            guard let c = context(p.baseAddress) else { return nil }; c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h)); let q = p.bindMemory(to: UInt8.self)
            func lum(_ i: Int) -> Int { (Int(q[i]) * 30 + Int(q[i + 1]) * 59 + Int(q[i + 2]) * 11) / 100 + (255 - Int(q[i + 3])) }
            var hist = [Int](repeating: 0, count: 256); for i in stride(from: 0, to: w * h * 4, by: 4) { hist[min(255, lum(i))] += 1 }
            // Papel: o tom mais comum entre os claros.
            let paper = (100...255).max { hist[$0] < hist[$1] } ?? 255, hi = Double(paper) - 28, lo = hi - 70; var x0 = w, x1 = -1, y0 = h, y1 = -1
            for i in 0..<(w * h) { let k = i * 4, a = min(1, max(0, (hi - Double(lum(k))) / (hi - lo))); for j in 0..<3 { q[k + j] = UInt8(Double(q[k + j]) * a) }; q[k + 3] = UInt8(Double(q[k + 3]) * a); if a > 0.35 { let x = i % w, y = i / w; x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
            guard x1 > x0, y1 > y0, let o = c.makeImage()?.cropping(to: CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1).insetBy(dx: -4, dy: -4).intersection(CGRect(x: 0, y: 0, width: w, height: h))) else { return nil }
            return UIImage(cgImage: o, scale: 2, orientation: .up)
        }
    }
}

struct SignatureBankView: View {
    let use: (UIImage) -> Void; var certificate: (() -> Void)?
    @ObservedObject private var bank = SignatureBank.shared
    @State private var drawing: Bool?
    @State private var photo: PhotosPickerItem?
    @State private var initials = false
    @State private var gone: SignatureBank.Item?
    @State private var picking = false
    @State private var file = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var p
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if let certificate { Button { dismiss(); certificate() } label: { HStack(spacing: 14) { Image(systemName: "checkmark.seal.fill").font(.title); VStack(alignment: .leading, spacing: 3) { Text("Assinar com certificado digital A1").font(.headline); Text("Validade jurídica com o seu certificado ICP‑Brasil").font(.footnote).opacity(0.85) }; Spacer(); Image(systemName: "chevron.right") }.foregroundStyle(.white).padding(18).background(LinearGradient(colors: [Color(hex: 0x2b3f9e), Color(hex: 0x7b4fc4)], startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 20)) }.buttonStyle(PressStyle()) }
                    group("Assinaturas", false); group("Rubricas", true)
                    Text("As imagens ficam só neste aparelho. A assinatura desenhada não substitui a assinatura com certificado digital.").font(.footnote).foregroundStyle(p.dim)
                }.padding(22)
            }.background(p.background).navigationTitle("Banco de assinaturas").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } }
        }
        .sheet(isPresented: Binding(get: { drawing != nil }, set: { if !$0 { drawing = nil } })) { let i = drawing == true; SignaturePad(initials: i) { im in save(im, i) }.themed() }
        .photosPicker(isPresented: $picking, selection: $photo, matching: .images)
        .fileImporter(isPresented: $file, allowedContentTypes: [.image]) { r in if case .success(let u) = r { let on = u.startAccessingSecurityScopedResource(); defer { if on { u.stopAccessingSecurityScopedResource() } }; take(try? Data(contentsOf: u)) } }
        .onChange(of: photo) { if let f = photo { photo = nil; Task { take(try? await f.loadTransferable(type: Data.self)) } } }
        .alert("Assinatura", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK", role: .cancel) {} } message: { Text(error ?? "") }
        .confirmationDialog("Apagar esta assinatura?", isPresented: Binding(get: { gone != nil }, set: { if !$0 { gone = nil } }), titleVisibility: .visible) { Button("Apagar", role: .destructive) { if let g = gone { bank.remove(g) } } }
    }
    private func take(_ d: Data?) { guard let d, let im = UIImage(data: d), let c = SignatureBank.clean(im) else { error = L("Não encontrei uma assinatura nesta imagem. Use uma foto nítida, em papel branco."); return }; save(c, initials) }
    private func save(_ im: UIImage, _ i: Bool) { do { try bank.add(im, initials: i) } catch { self.error = error.localizedDescription } }
    private func group(_ t: LocalizedStringKey, _ i: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(t).font(.title3.bold())
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
                ForEach(bank.items.filter { $0.initials == i }) { s in
                    Button { dismiss(); use(s.image) } label: { Image(uiImage: s.image).resizable().scaledToFit().padding(12).frame(maxWidth: .infinity).frame(height: 96).background(.white, in: RoundedRectangle(cornerRadius: 16)).overlay(RoundedRectangle(cornerRadius: 16).stroke(p.dim.opacity(0.25))) }.buttonStyle(PressStyle()).accessibilityLabel(t)
                        .accessibilityLabel(i ? "Rubrica" : "Assinatura")
                        .contextMenu { Button("Apagar", systemImage: "trash", role: .destructive) { gone = s } }
                }
                Menu { Button("Desenhar", systemImage: "scribble") { drawing = i }; Button("Foto da biblioteca", systemImage: "photo") { initials = i; picking = true }; Button("Imagem dos arquivos", systemImage: "folder") { initials = i; file = true } } label: { Label("Adicionar", systemImage: "plus").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).frame(height: 96).overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(p.accent.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [6]))) }
            }
        }
    }
}

struct SignaturePad: View {
    var initials = false; let done: (UIImage) -> Void
    @State private var canvas = PKCanvasView()
    @State private var ink = 0
    @Environment(\.dismiss) private var dismiss
    private let inks: [UIColor] = [UIColor(red: 0.05, green: 0.1, blue: 0.45, alpha: 1), .black, UIColor(red: 0.1, green: 0.3, blue: 0.9, alpha: 1)]
    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                Pad(canvas: canvas, color: inks[ink]).background(.white, in: RoundedRectangle(cornerRadius: 16)).overlay(alignment: .bottom) { Rectangle().fill(.gray.opacity(0.4)).frame(height: 1).padding(.horizontal, 40).padding(.bottom, 60).allowsHitTesting(false) }.frame(maxHeight: 300)
                HStack(spacing: 16) { ForEach(inks.indices, id: \.self) { i in Button { ink = i } label: { Circle().fill(Color(uiColor: inks[i])).frame(width: 30, height: 30).overlay(Circle().stroke(.tint, lineWidth: ink == i ? 3 : 0).padding(-5)) }.accessibilityLabel(L("Cor {0}", i + 1)) } }
                Text("Assine com o dedo ou o Apple Pencil. A assinatura fica só neste aparelho.").font(.footnote).foregroundStyle(.secondary); Spacer()
            }.padding().navigationTitle(initials ? "Rubrica" : "Assinatura").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                    ToolbarItem(placement: .primaryAction) { Button("Limpar") { canvas.drawing = PKDrawing() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Salvar") {
                        let b = canvas.drawing.bounds; guard !b.isEmpty else { dismiss(); return }; var im: UIImage?
                        // Tinta escura mesmo com o app em modo escuro: o papel do PDF é branco.
                        UITraitCollection(userInterfaceStyle: .light).performAsCurrent { im = canvas.drawing.image(from: b.insetBy(dx: -8, dy: -8), scale: 3) }
                        dismiss(); if let im { done(im) }
                    } }
                }
        }.interactiveDismissDisabled()
    }
    private struct Pad: UIViewRepresentable {
        let canvas: PKCanvasView, color: UIColor
        func makeUIView(context: Context) -> PKCanvasView { canvas.drawingPolicy = .anyInput; canvas.backgroundColor = .clear; canvas.isScrollEnabled = false; canvas.overrideUserInterfaceStyle = .light; return canvas }
        func updateUIView(_ v: PKCanvasView, context: Context) { v.tool = PKInkingTool(.pen, color: color, width: 5) }
    }
}

/// Assina um ou vários PDFs com certificado A1. O original é preservado: o resultado é uma cópia "(assinado)".
struct CertificateSignSheet: View {
    let files: [FileEntry]; var spot: (page: Int, point: CGPoint)?; var source: (() throws -> URL)?; var finished: ([FileEntry]) -> Void = { _ in }
    @ObservedObject private var bank = SignatureBank.shared
    @State private var list = CertificateStore.list()
    @State private var chosen: String?
    @State private var password = ""
    @State private var visible = true
    @State private var image: String?
    @State private var corner = PDFSigner.Corner.bottomRight
    @State private var last = true
    @State private var reason = ""
    @State private var picking = false
    @State private var pending: Data?
    @State private var newPassword = ""
    @State private var error: String?
    @State private var working = false
    @State private var gone: CertificateStore.Item?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var p
    private var cert: CertificateStore.Item? { list.first { $0.id == chosen } }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(list) { c in
                        Button { chosen = c.id } label: { HStack(spacing: 12) { Image(systemName: c.expired ? "xmark.seal.fill" : "checkmark.seal.fill").foregroundStyle(c.expired ? .red : p.accent).font(.title3); VStack(alignment: .leading, spacing: 2) { Text(c.name.replacingOccurrences(of: ":\\d+$", with: "", options: .regularExpression)).foregroundStyle(p.text); Text(L(c.expired ? "Vencido em {0}" : "Válido até {0}", c.until.formatted(date: .abbreviated, time: .omitted)) + (c.issuer.isEmpty ? "" : " · " + c.issuer)).font(.caption).foregroundStyle(p.dim) }; Spacer(); if chosen == c.id { Image(systemName: "checkmark").foregroundStyle(p.accent) } } }
                            .disabled(c.expired).swipeActions { Button("Remover", role: .destructive) { gone = c } }
                    }
                    Button("Adicionar certificado A1", systemImage: "plus.circle") { picking = true }
                } header: { Text("Certificado") } footer: { Text("Arquivo .pfx ou .p12. Ele fica só neste aparelho, fora do backup.") }
                if cert != nil { Section { SecureField("Senha do certificado", text: $password).textContentType(.oneTimeCode) } footer: { Text("A senha é usada agora e não fica guardada.") } }
                Section("Aparência") {
                    Toggle("Mostrar carimbo na página", isOn: $visible)
                    if visible {
                        if spot == nil { Picker("Página", selection: $last) { Text("Última").tag(true); Text("Primeira").tag(false) }; Picker("Posição", selection: $corner) { ForEach(PDFSigner.Corner.allCases) { Text(L($0.title)).tag($0) } } }
                        if !bank.items.isEmpty { ScrollView(.horizontal, showsIndicators: false) { HStack { Button { image = nil } label: { Text("Só texto").font(.footnote.weight(.semibold)).frame(width: 96, height: 58).overlay(RoundedRectangle(cornerRadius: 12).stroke(image == nil ? p.accent : p.dim.opacity(0.3), lineWidth: image == nil ? 2.5 : 1)) }; ForEach(bank.items) { s in Button { image = s.id } label: { Image(uiImage: s.image).resizable().scaledToFit().padding(6).frame(width: 96, height: 58).background(.white, in: RoundedRectangle(cornerRadius: 12)).overlay(RoundedRectangle(cornerRadius: 12).stroke(image == s.id ? p.accent : p.dim.opacity(0.3), lineWidth: image == s.id ? 2.5 : 1)) } } }.buttonStyle(.plain).padding(.vertical, 4) } }
                    }
                    TextField("Motivo (opcional)", text: $reason)
                }
                Section { ForEach(files) { Label($0.name, systemImage: "doc.richtext") } } header: { Text(files.count == 1 ? "Documento" : "Documentos") } footer: { Text("O original não muda. A cópia assinada é salva na mesma pasta com “(assinado)” no nome.") }
                if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
            }.gcpForm().navigationTitle("Assinatura digital").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { if working { ProgressView() } else { Button("Assinar") { sign() }.bold().disabled(cert == nil || cert?.expired == true || password.isEmpty) } } }
        }
        .onAppear { chosen = chosen ?? list.first { !$0.expired }?.id }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.pkcs12] + ["pfx", "p12"].compactMap { UTType(filenameExtension: $0) }) { r in
            switch r { case .success(let u): let on = u.startAccessingSecurityScopedResource(); defer { if on { u.stopAccessingSecurityScopedResource() } }; do { pending = try Data(contentsOf: u) } catch { self.error = error.localizedDescription }; case .failure(let e): error = e.localizedDescription }
        }
        .alert("Senha do certificado", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil; newPassword = "" } })) {
            SecureField("Senha", text: $newPassword)
            Button("Adicionar") { if let d = pending { do { let i = try CertificateStore.add(d, password: newPassword); list = CertificateStore.list(); chosen = i.id; password = newPassword; error = nil } catch { self.error = error.localizedDescription } } }
            Button("Cancelar", role: .cancel) {}
        } message: { Text("Ela confirma que o arquivo abre. Será pedida de novo a cada assinatura.") }
        .confirmationDialog("Remover este certificado do app?", isPresented: Binding(get: { gone != nil }, set: { if !$0 { gone = nil } }), titleVisibility: .visible) { Button("Remover", role: .destructive) { if let g = gone { CertificateStore.remove(g); list = CertificateStore.list(); if chosen == g.id { chosen = nil } } } } message: { Text("O arquivo original que você importou não é apagado.") }
        .interactiveDismissDisabled(working)
    }
    private func sign() {
        guard let cert else { return }; working = true; error = nil
        let w = password, why = reason.trimmingCharacters(in: .whitespacesAndNewlines), im = visible ? bank.items.first { $0.id == image }?.image : nil
        Task {
            defer { working = false }
            do {
                let key = try CertificateStore.open(cert, password: w); try key.check(); var out: [FileEntry] = []
                for f in files {
                    let u: URL; if let source { u = try source() } else { u = try await CloudCache.local(f) }
                    let place = visible ? PDFSigner.Stamp(page: spot?.page ?? (last ? .max : 0), center: spot?.point, image: im, corner: corner) : nil
                    let d = try await Task.detached { try PDFSigner.sign(LocalSource.read(u) { try Data(contentsOf: $0) }, key: key, stamp: place, reason: why) }.value
                    let dir = try TempFolder.make(); defer { try? FileManager.default.removeItem(at: dir) }
                    let s = try Places.shared.source(f.source), folder = FolderRef(source: f.source, path: f.parent ?? "", name: ""), name = FileNames.free((f.name as NSString).deletingPathExtension + " (\(L("assinado"))).pdf", taken: Set(try await s.list(folder).map(\.name)))
                    let t = dir.appendingPathComponent(name); try d.write(to: t); try await s.store(t, name: name, in: folder, replacing: nil, progress: { _ in }); Explorer.shared.changed(folder)
                    if let e = try await s.list(folder).first(where: { $0.name == name }) { out.append(e) }
                }
                password = ""; dismiss(); Busy.shared.say(files.count == 1 ? L("Documento assinado") : L("{0} documentos assinados", files.count)); finished(out)
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct SignatureReportView: View {
    let file: URL
    @State private var list: [PDFSigner.Report]?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var p
    var body: some View {
        NavigationStack {
            List {
                if let list { if list.isEmpty { ContentUnavailableView("Sem assinatura digital", systemImage: "seal", description: Text("Este PDF não tem assinaturas com certificado.")) }
                    ForEach(list) { r in HStack(alignment: .top, spacing: 14) {
                        Image(systemName: r.state == .intact ? "checkmark.seal.fill" : r.state == .broken ? "xmark.seal.fill" : "questionmark.circle.fill").font(.title).foregroundStyle(r.state == .intact ? .green : r.state == .broken ? .red : .orange)
                        VStack(alignment: .leading, spacing: 4) { Text(r.signer.isEmpty ? L("Assinatura") : r.signer).font(.headline); Text(r.state == .intact ? L(r.whole ? "Íntegra: o documento não mudou depois da assinatura." : "Íntegra, com conteúdo acrescentado ao arquivo depois dela.") : r.state == .broken ? L("Inválida: o documento foi alterado.") : L("Formato não reconhecido por esta conferência.")).font(.subheadline); if !r.issuer.isEmpty { Text(L("Emitido por {0}", r.issuer)).font(.caption).foregroundStyle(p.dim) }; if let d = r.date { Text(d.formatted(date: .long, time: .shortened)).font(.caption).foregroundStyle(p.dim) } }
                    }.padding(.vertical, 6) }
                    if !list.isEmpty { Section { Link(destination: URL(string: "https://validar.iti.gov.br")!) { Label("Abrir o validador oficial (ITI)", systemImage: "safari") } } footer: { Text("O app confere se o conteúdo mudou. A confiança do certificado e a revogação são conferidas no validador oficial.") } }
                } else { ProgressView() }
            }.gcpForm().navigationTitle("Assinaturas digitais").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } }
        }.task { let u = file; list = await Task.detached { (try? LocalSource.read(u) { try Data(contentsOf: $0) }).map(PDFSigner.verify) ?? [] }.value }
    }
}
