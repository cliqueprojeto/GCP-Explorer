import SwiftUI
import UniformTypeIdentifiers

/// Catálogo único de ferramentas: alimenta o Início, a página de Ferramentas, os menus dos arquivos e a barra de seleção.
@MainActor
struct QuickTool: Identifiable {
    enum Group: String, CaseIterable, Identifiable { case docs = "Documentos e PDF", create = "Criar", image = "Fotos e imagens", audio = "Áudio e música", video = "Vídeo", files = "Arquivos e nuvem", ai = "Assistente"; nonisolated var id: Self { self } }
    let id: String, title: String, icon: String, color: UInt32, group: Group
    /// Serve para estes arquivos? `nil`: não depende de arquivo.
    var fits: (([FileEntry]) -> Bool)?
    /// Sem arquivos: abre a escolha ou a tela vazia.
    let run: ([FileEntry]) -> Void

    static func all(of l: [FileEntry], _ k: Set<FileKind>) -> Bool { !l.isEmpty && l.allSatisfy { k.contains($0.kind) } }
    private static func pdf(_ t: PDFTool, _ c: UInt32) -> QuickTool {
        QuickTool(id: "pdf." + t.rawValue, title: t.title, icon: t.icon, color: c, group: .docs, fits: { l in !l.isEmpty && l.allSatisfy { !$0.isFolder && t.accepts($0.ext) } && (t != .merge || l.count > 1) && (t.many || l.count == 1) }) { l in
            if l.isEmpty { Explorer.shared.sheet = .pdfTool(t, []) } else { Explorer.shared.locals(l) { Explorer.shared.sheet = .pdfTool(t, $0) } }
        }
    }
    private static func media(_ id: String, _ t: String, _ i: String, _ c: UInt32, _ g: Group, _ k: Set<FileKind>, one: Bool = false, pick: Bool = false, copy: Bool = false, _ f: @escaping ([MediaItem]) -> Void) -> QuickTool {
        QuickTool(id: id, title: t, icon: i, color: c, group: g, fits: { all(of: $0, k) && (!one || $0.count == 1) }) { l in
            if !l.isEmpty, !copy { Explorer.shared.locals(l) { u in let i = zip(u, l).compactMap { MediaLibrary.shared.open($0, $1) }; if !i.isEmpty { f(i) } } }
            else if !l.isEmpty { Explorer.shared.withMedia(l, f) }
            else if pick { Importer.shared.ask(k.contains(.image) ? [.image] : k.contains(.video) && k.contains(.audio) ? [.audiovisualContent] : k.contains(.video) ? [.movie] : [.audio], many: !one) { Explorer.shared.withMedia(urls: $0, f) } }
            else { f([]) }
        }
    }
    static let list: [QuickTool] = {
        let ex = Explorer.shared, app = AppState.shared
        var o: [QuickTool] = [
            QuickTool(id: "scan", title: "Digitalizar", icon: "doc.viewfinder", color: 0xff5a52, group: .docs) { _ in ex.screen = .scan(ex.output) },
            QuickTool(id: "sign", title: "Assinar PDF", icon: "signature", color: 0x3f6df6, group: .docs, fits: { $0.count == 1 && $0[0].ext == "pdf" }) { l in ex.editPDF(l.first, .sign) },
            QuickTool(id: "cert", title: "Assinatura digital A1", icon: "checkmark.seal.fill", color: 0x7b4fc4, group: .docs, fits: { !$0.isEmpty && $0.allSatisfy { $0.ext == "pdf" } }) { l in if l.isEmpty { Importer.shared.ask([.pdf]) { if let u = $0.first { PDFSession.start = .seal; ex.receive(u) } } } else { ex.sheet = .certificate(l) } },
            QuickTool(id: "cert.check", title: "Conferir assinaturas", icon: "seal.fill", color: 0x2fb457, group: .docs, fits: { $0.count == 1 && $0[0].ext == "pdf" }) { l in if let e = l.first { ex.local(e) { ex.sheet = .signatures($0) } } else { Importer.shared.ask([.pdf]) { if let u = $0.first { ex.sheet = .signatures(u) } } } },
            QuickTool(id: "pdf.edit", title: "Editar PDF", icon: "character.cursor.ibeam", color: 0xe0484a, group: .docs, fits: { $0.count == 1 && $0[0].ext == "pdf" }) { l in ex.editPDF(l.first, .edit) },
            QuickTool(id: "annotate", title: "Anotar PDF", icon: "pencil.tip.crop.circle", color: 0xf2a33a, group: .docs, fits: { $0.count == 1 && $0[0].ext == "pdf" }) { l in ex.editPDF(l.first, .pen) },
            pdf(.merge, 0xf2773a), pdf(.split, 0xe0567a), pdf(.compress, 0x2fb457), pdf(.images, 0x34c7a0), pdf(.ocr, 0x8b6cf0), pdf(.toWord, 0x3f86f7), pdf(.office, 0x2b8fd6), pdf(.toImages, 0xe060c8), pdf(.toText, 0x6c7a99),
            pdf(.protect, 0xc79a4b), pdf(.unlock, 0xa3b13c), pdf(.watermark, 0x46b3d6), pdf(.numbers, 0x9a6bd0), pdf(.rotate, 0xd6694a), pdf(.flatten, 0x7d8597),

            QuickTool(id: "note", title: "Nova nota", icon: "square.and.pencil", color: 0xf2c230, group: .create) { _ in ex.newNote() },
            QuickTool(id: "folder", title: "Nova pasta", icon: "folder.badge.plus", color: 0x4c9ffe, group: .create) { _ in ex.show(ex.output); ex.naming = true },
            media("qr", "QR Code", "qrcode", 0x4b5563, .create, []) { _ in app.tool = .qr },
            media("collage", "Colagem e HQ", "rectangle.3.offgrid", 0xe0567a, .create, [.image], copy: true) { app.tool = .collage($0) },
            QuickTool(id: "film", title: "Editor de Filmes", icon: "film.fill", color: 0xff9f0a, group: .create) { _ in app.tab = .film; ex.section = .media },

            media("photo", "Editar foto", "slider.horizontal.3", 0x34c7a0, .image, [.image], one: true, pick: true) { if let i = $0.first { app.tool = .edit(i) } },
            media("convert", "Converter mídia", "arrow.triangle.2.circlepath", 0x2b8fd6, .image, [.image, .video, .audio]) { app.tool = .converter($0) },
            media("print", "Imprimir fotos", "printer.fill", 0x6c7a99, .image, [.image]) { app.tool = .print($0) },
            media("sheet", "Folha de contato", "square.grid.3x3.fill", 0x9a6bd0, .image, [.image]) { app.tool = .contactSheet($0) },
            QuickTool(id: "gallery", title: "Galeria", icon: "photo.stack.fill", color: 0x8b9cff, group: .image) { _ in app.tab = .library; ex.section = .media },

            QuickTool(id: "audio.edit", title: "Editar áudio", icon: "waveform.path", color: 0xaf6cf5, group: .audio, fits: { $0.count == 1 && $0[0].kind == .audio }) { l in
                if let e = l.first { ex.local(e) { u in app.tool = MediaLibrary.shared.open(u, e).map { .audioStudio($0) } ?? .audioFile(u) } } else { Importer.shared.ask([.audio]) { if let u = $0.first { app.tool = .audioFile(u) } } }
            },
            QuickTool(id: "audio.rec", title: "Gravar áudio", icon: "mic.fill", color: 0xff453a, group: .audio) { _ in app.tool = .audioStudio(nil) },
            media("voice", "Separar voz", "person.wave.2.fill", 0xe060c8, .audio, [.audio], one: true) { app.tool = .separate($0.first) },
            QuickTool(id: "tuner", title: "Afinador", icon: "tuningfork", color: 0xc79a4b, group: .audio) { _ in app.tool = .tuner },
            QuickTool(id: "music", title: "Músicas", icon: "music.note.list", color: 0x30b158, group: .audio) { _ in app.tab = .music; ex.section = .media },

            media("video.audio", "Vídeo em áudio", "waveform.circle.fill", 0xf2773a, .video, [.video], pick: true) { app.tool = .converter($0) },
            QuickTool(id: "download", title: "Baixar da web", icon: "arrow.down.circle.fill", color: 0x0a9bd6, group: .video) { _ in app.go(.downloads); ex.section = .media },

            QuickTool(id: "import", title: "Importar", icon: "square.and.arrow.down.fill", color: 0x3f8cff, group: .files) { _ in Importer.shared.files = true },
            QuickTool(id: "photos", title: "Importar do Fotos", icon: "photo.on.rectangle.angled", color: 0xf25c9a, group: .files) { _ in Importer.shared.photos = true },
            QuickTool(id: "unzip", title: "Abrir compactado", icon: "archivebox.fill", color: 0xb8863b, group: .files, fits: { $0.count == 1 && Archive.ext.contains($0[0].ext) }) { l in if let e = l.first { ex.open(e) } else { Importer.shared.ask([.archive, .data]) { if let u = $0.first { ex.receive(u) } } } },
            QuickTool(id: "zip", title: "Compactar", icon: "doc.zipper", color: 0xc79a4b, group: .files, fits: { !$0.isEmpty }) { l in if l.isEmpty { ex.show(ex.output); ex.active.selecting = true; Busy.shared.say(L("Selecione os itens e toque em Compactar.")) } else { ex.sheet = .compress(l) } },
            QuickTool(id: "web", title: "Navegador", icon: "globe", color: 0x34c7a0, group: .files) { _ in ex.section = .browser },
            QuickTool(id: "wifi", title: "Enviar por Wi‑Fi", icon: "wifi", color: 0xaf6cf5, group: .files) { _ in ex.section = .wifi },
            QuickTool(id: "cloud", title: "Conectar nuvem", icon: "cloud.fill", color: 0x2f6bff, group: .files) { _ in ex.section = .accounts },
            QuickTool(id: "organize", title: "Organizar pastas", icon: "folder.badge.gearshape", color: 0x5b8def, group: .files) { _ in app.tool = .organizer },
            QuickTool(id: "storage", title: "Otimizar espaço", icon: "chart.pie.fill", color: 0x46b3d6, group: .files) { _ in ex.section = .space },
        ]
        let read: ([FileEntry]) -> Bool = { l in !l.isEmpty && l.count <= 5 && l.allSatisfy { DocText.reads($0) } }
        o += [QuickTool(id: "ai", title: "Perguntar ao assistente", icon: "sparkles", color: 0x7b5cf5, group: .ai, fits: read) { ex.sheet = .assistant($0, nil) }]
        for t in DocTask.allCases { o.append(QuickTool(id: "ai." + t.rawValue, title: t.title, icon: t.icon, color: t.color, group: .ai, fits: read) { l in ex.sheet = .assistant(l, t) }) }
        return o
    }()
    static func matching(_ l: [FileEntry]) -> [QuickTool] { l.isEmpty ? [] : visible.filter { $0.fits?(l) == true } }
    static var visible: [QuickTool] { list.filter { HiddenTools.shared.shows($0.id) } }
}

/// Ferramentas fixadas no Início. Toque e segure para fixar ou tirar.
@MainActor
final class PinnedTools: ObservableObject {
    static let shared = PinnedTools()
    static let standard = ["scan", "sign", "pdf.merge", "import", "note", "audio.edit", "photo", "ai", "pdf.compress", "web", "wifi", "unzip"]
    @Published var ids: [String] = UserDefaults.standard.stringArray(forKey: "ex.tools") ?? standard { didSet { UserDefaults.standard.set(ids, forKey: "ex.tools") } }
    var tools: [QuickTool] { ids.compactMap { i in QuickTool.visible.first { $0.id == i } } }
    func toggle(_ t: QuickTool) { if let i = ids.firstIndex(of: t.id) { ids.remove(at: i) } else { ids.append(t.id) } }
}

struct ToolTile: View {
    let tool: QuickTool; var files: [FileEntry] = []
    /// Quem mostra a ferramenta pode fechar a própria tela antes de executá-la.
    var launch: ((@escaping () -> Void) -> Void)?
    @ObservedObject private var pins = PinnedTools.shared
    @Environment(\.palette) private var p
    var body: some View {
        Button { if let launch { launch { tool.run(files) } } else { tool.run(files) } } label: {
            VStack(spacing: 9) {
                Image(systemName: tool.icon).font(.title3.weight(.semibold)).foregroundStyle(.white).frame(width: 52, height: 52).background(Color(hex: tool.color).gradient, in: RoundedRectangle(cornerRadius: 15)).shadow(color: Color(hex: tool.color).opacity(0.28), radius: 6, y: 3)
                Text(L(tool.title)).font(.caption.weight(.medium)).multilineTextAlignment(.center).lineLimit(2, reservesSpace: true).minimumScaleFactor(0.85)
            }.frame(maxWidth: .infinity).padding(.vertical, 12).padding(.horizontal, 6).background(p.surface, in: RoundedRectangle(cornerRadius: 18))
        }.buttonStyle(PressStyle()).hoverEffect(.lift)
            .contextMenu { let on = pins.ids.contains(tool.id); Button(on ? "Tirar do Início" : "Fixar no Início", systemImage: on ? "pin.slash" : "pin") { withAnimation { pins.toggle(tool) } }; Button("Ocultar ferramenta", systemImage: "eye.slash") { withAnimation { HiddenTools.shared.set([tool.id], false) } } }
    }
}
struct ToolGrid: View {
    let tools: [QuickTool]; var files: [FileEntry] = []
    var body: some View { LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 170), spacing: 10, alignment: .top)], alignment: .leading, spacing: 10) { ForEach(tools) { ToolTile(tool: $0, files: files) } } }
}
struct AllToolsPage: View {
    @ObservedObject private var hidden = HiddenTools.shared
    @State private var query = ""
    @Environment(\.palette) private var p
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                ForEach(QuickTool.Group.allCases) { g in
                    let l = QuickTool.visible.filter { $0.group == g && (query.isEmpty || L($0.title).localizedStandardContains(query)) }
                    if !l.isEmpty { VStack(alignment: .leading, spacing: 12) { Text(L(g.rawValue)).font(.title3.bold()); ToolGrid(tools: l) } }
                }
                Text("Toque e segure uma ferramenta para fixar no Início ou ocultar.").font(.footnote).foregroundStyle(p.dim)
                if !hidden.ids.isEmpty { Button(L("Mostrar {0} ocultas", hidden.ids.count), systemImage: "eye") { withAnimation { hidden.ids = [] } }.buttonStyle(.gcp) }
            }.padding(24)
        }.background(p.background).searchable(text: $query, prompt: "Buscar ferramenta").navigationTitle("Ferramentas").navigationBarTitleDisplayMode(.inline)
    }
}
/// Faixa colorida que muda conforme os arquivos selecionados ou abertos.
struct ContextStrip: View {
    let files: [FileEntry]
    @ObservedObject private var hidden = HiddenTools.shared
    @Environment(\.palette) private var p
    var body: some View {
        let l = QuickTool.matching(files)
        if !l.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(l) { t in
                        Button { t.run(files) } label: { HStack(spacing: 8) { Image(systemName: t.icon).font(.footnote.weight(.bold)).foregroundStyle(.white).frame(width: 30, height: 30).background(Color(hex: t.color).gradient, in: RoundedRectangle(cornerRadius: 9)); Text(L(t.title)).font(.footnote.weight(.semibold)).lineLimit(1) }.padding(.leading, 6).padding(.trailing, 12).frame(height: 42).background(p.surface, in: RoundedRectangle(cornerRadius: 13)) }.buttonStyle(PressStyle())
                    }
                }.padding(.horizontal, 12).padding(.vertical, 8)
            }.background(p.panel)
        }
    }
}
/// O mesmo catálogo em forma de menu, para arquivos abertos.
struct ContextMenuTools: View {
    let files: [FileEntry]; var before: (() -> Void)?
    var body: some View { ForEach(QuickTool.matching(files).filter { $0.id != "zip" }) { t in Button(L(t.title), systemImage: t.icon) { before?(); Task { if before != nil { try? await Task.sleep(for: .milliseconds(700)) }; t.run(files) } } } }
}

// MARK: Compactados

struct CompressSheet: View {
    let items: [FileEntry]
    @State private var name = ""
    @State private var format = Archive.Format.zip
    @State private var password = ""
    @State private var again = ""
    @Environment(\.dismiss) private var dismiss
    private var ok: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty && (format != .zipSecret || password.count >= 4 && password == again) }
    var body: some View {
        NavigationStack {
            Form {
                Section { TextField("Nome", text: $name).autocorrectionDisabled(); Picker("Formato", selection: $format) { ForEach(Archive.Format.allCases) { Text(L($0.name)).tag($0) } } }
                if format == .zipSecret { Section { SecureField("Senha", text: $password).textContentType(.newPassword); SecureField("Repita a senha", text: $again).textContentType(.newPassword) } footer: { Text("Guarde a senha: sem ela não há como abrir. No Windows, use 7‑Zip ou WinRAR.") } }
                Section("Itens") { ForEach(items.prefix(20)) { Label($0.name, systemImage: $0.kind.icon) }; if items.count > 20 { Text(L("e mais {0}", items.count - 20)) } }
            }.gcpForm().navigationTitle("Compactar").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button("Compactar") { dismiss(); Explorer.shared.compress(items, name: name, format: format, password: password) }.bold().disabled(!ok) } }
        }.onAppear { name = items.count == 1 ? (items[0].name as NSString).deletingPathExtension : L("Arquivos") }
    }
}
/// Conteúdo do compactado antes de extrair: tudo ou só o que interessa.
struct ArchiveSheet: View {
    let entry: FileEntry, file: URL
    @State private var items: [Archive.Item]?
    @State private var picked: Set<String> = []
    @State private var password = ""
    @State private var error: String?
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var p
    var body: some View {
        NavigationStack {
            List {
                if ["zip", "cbz", "jar"].contains(entry.ext) { Section { SecureField("Senha, se houver", text: $password).onSubmit(load) } }
                if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                if let items {
                    Section(L("{0} itens", items.count)) {
                        ForEach(items.filter { query.isEmpty || $0.name.localizedStandardContains(query) }.prefix(2000)) { i in
                            Button { if picked.contains(i.id) { picked.remove(i.id) } else { picked.insert(i.id) } } label: {
                                HStack { Image(systemName: picked.contains(i.id) ? "checkmark.circle.fill" : "circle").foregroundStyle(picked.contains(i.id) ? p.accent : p.dim); Image(systemName: i.isFolder ? "folder.fill" : FileKind.of((i.name as NSString).pathExtension.lowercased()).icon).foregroundStyle(i.isFolder ? FileKind.folder.color : p.dim).frame(width: 26); Text(i.name).foregroundStyle(p.text).lineLimit(1).truncationMode(.middle); Spacer(); if !i.isFolder { Text(i.size.formatted(.byteCount(style: .file))).font(.caption).foregroundStyle(p.dim) } }
                            }
                        }
                    }
                } else if error == nil { ProgressView() }
            }.gcpForm().searchable(text: $query).navigationTitle(entry.name).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button(picked.isEmpty ? "Extrair tudo" : "Extrair seleção") { dismiss(); Explorer.shared.extract(entry, password: password, only: picked.isEmpty ? nil : picked) }.bold().disabled(items?.isEmpty != false) } }
        }.task { load() }
    }
    private func load() { error = nil; let u = file, w = password; Task { do { items = try await Task.detached { try LocalSource.read(u) { try Archive.items($0, password: w) } }.value } catch { self.error = error.localizedDescription } } }
}
