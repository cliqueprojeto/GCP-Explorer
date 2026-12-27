import PDFKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

extension PDFSession {
    /// Página e giro dela, para desfazer mudanças de ordem.
    struct Leaf { let page: PDFPage, turn: Int }
    func leaves() -> [Leaf] { guard let d = document else { return [] }; return (0..<d.pageCount).compactMap { d.page(at: $0).map { Leaf(page: $0, turn: $0.rotation) } } }
    /// Põe o documento exatamente nesta ordem.
    func arrange(_ l: [Leaf]) {
        guard let d = document, !l.isEmpty else { return }
        for x in l where x.page.rotation != x.turn { x.page.rotation = x.turn }
        let want = l.map(\.page), keep = Set(want.map(ObjectIdentifier.init))
        for (i, q) in want.enumerated() where d.page(at: i) !== q { if q.document === d { d.removePage(at: d.index(for: q)) }; d.insert(q, at: i) }
        while d.pageCount > want.count { d.removePage(at: d.pageCount - 1) }
        for i in stride(from: d.pageCount - 1, through: 0, by: -1) { if let q = d.page(at: i), !keep.contains(ObjectIdentifier(q)), d.pageCount > 1 { d.removePage(at: i) } }
    }
    private func chosen(_ s: [Int]) -> [PDFPage] { s.sorted().compactMap { document?.page(at: $0) } }
    func turn(_ s: [Int], _ by: Int) { for q in chosen(s) { q.rotation = (q.rotation + by + 360) % 360 }; pagesChanged() }
    func removePages(_ s: [Int]) {
        guard let d = document else { return }
        guard s.count < d.pageCount else { Busy.shared.say(L("O PDF precisa ter ao menos uma página.")); return }
        for i in s.sorted(by: >) { d.removePage(at: i) }; pagesChanged(); Busy.shared.say(s.count == 1 ? L("Página removida. Toque em Desfazer para voltar.") : L("{0} páginas removidas. Toque em Desfazer para voltar.", s.count))
    }
    func duplicatePages(_ s: [Int]) { guard let d = document, let last = s.max() else { return }; for (n, q) in chosen(s).enumerated() { if let c = q.copy() as? PDFPage { d.insert(c, at: last + 1 + n) } }; pagesChanged() }
    func movePages(_ s: [Int], to: Int) {
        guard let d = document else { return }; let l = chosen(s), at = to - s.filter { $0 < to }.count
        for q in l { d.removePage(at: d.index(for: q)) }; for (n, q) in l.enumerated() { d.insert(q, at: min(d.pageCount, max(0, at) + n)) }; pagesChanged()
    }
    func blank(at i: Int) {
        guard let d = document else { return }; let near = d.page(at: max(0, i - 1)) ?? d.page(at: 0), q = PDFPage(), s = near.map(PDFEngine.size) ?? CGSize(width: 595, height: 842)
        q.setBounds(CGRect(origin: .zero, size: s), for: .mediaBox); q.setBounds(CGRect(origin: .zero, size: s), for: .cropBox); d.insert(q, at: min(i, d.pageCount)); pagesChanged(); go(i)
    }
    func insert(_ urls: [URL], at i: Int) throws {
        guard let d = document else { return }; var at = min(i, d.pageCount)
        for u in urls {
            let ok = u.startAccessingSecurityScopedResource(); defer { if ok { u.stopAccessingSecurityScopedResource() } }
            if u.pathExtension.lowercased() == "pdf" { let o = try PDFEngine.open(u); for k in 0..<o.pageCount { if let q = o.page(at: k)?.copy() as? PDFPage { d.insert(q, at: at); at += 1 } } }
            else { guard let im = try LocalSource.read(u, { UIImage(data: try Data(contentsOf: $0)) }), let q = PDFPage(image: im) else { throw PDFEngine.Failure(L("Não foi possível abrir esta imagem.")) }; d.insert(q, at: at); at += 1 }
        }
        pagesChanged(); go(i)
    }
    func insert(_ im: [UIImage], at i: Int) { guard let d = document else { return }; for (n, x) in im.enumerated() { if let q = PDFPage(image: x) { d.insert(q, at: min(d.pageCount, i + n)) } }; pagesChanged(); go(i) }
    /// Copia as páginas para um arquivo novo, na mesma pasta do original.
    func extract(_ s: [Int], remove: Bool) throws {
        let d = PDFDocument(); for q in chosen(s) { if let c = q.copy() as? PDFPage { d.insert(c, at: d.pageCount) } }
        let label = s.count == 1 ? L("página {0}", s[0] + 1) : L("páginas {0} a {1}", (s.min() ?? 0) + 1, (s.max() ?? 0) + 1), dir = try TempFolder.make(), u = dir.appendingPathComponent((entry.name as NSString).deletingPathExtension + " - " + label + ".pdf")
        try PDFEngine.write(d, u); Transfers.shared.save([u], to: home, title: L("Extrair páginas"), cleanup: dir)
        if remove { removePages(s) } else { Busy.shared.say(L("Páginas salvas em {0}", u.lastPathComponent)) }
    }
    private var home: FolderRef { FolderRef(source: entry.source, path: entry.parent ?? "", name: "") }
    func picture(_ i: Int) -> UIImage? { document?.page(at: i).map { PDFEngine.render($0, scale: 2) } }
    func go(_ i: Int) { if let d = document, let q = d.page(at: min(max(0, i), d.pageCount - 1)) { view.go(to: q) } }
}

/// Folha larga, para caber mais páginas.
struct WideSheet: ViewModifier { func body(content: Content) -> some View { if #available(iOS 18, *) { content.presentationSizing(.page) } else { content } } }

/// Miniaturas das páginas: tocar abre, segurar mostra as ações, arrastar muda a ordem.
struct PageThumbs: View {
    @ObservedObject var s: PDFSession
    /// Em grade ocupa a tela toda; em coluna fica ao lado do documento.
    var grid = false
    var close: (() -> Void)?
    @State private var picking = false
    @State private var picked: Set<Int> = []
    @State private var into: Into?
    @State private var over: Int?
    @State private var photos: [PhotosPickerItem] = []
    @State private var choosing: Int?
    @State private var error: String?
    @State private var share: SharePayload?
    @Environment(\.palette) private var p
    private struct Into: Identifiable { let id: Int }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Button(picking ? "Concluir" : "Selecionar") { withAnimation { picking.toggle(); picked = [] } }.font(.footnote.weight(.semibold))
                if picking, grid { let n = s.document?.pageCount ?? 0; Button(picked.count == n ? "Limpar" : "Selecionar tudo") { picked = picked.count == n ? [] : Set(0..<n) }.font(.footnote.weight(.semibold)).padding(.leading, 10) } else if grid { Text("Segure uma página para ver as ações").font(.footnote).foregroundStyle(p.dim).padding(.leading, 10) }
                Spacer()
                Menu { add(at: s.page + 1) } label: { Image(systemName: "plus").font(.body.weight(.semibold)).frame(width: 40, height: 36).contentShape(Rectangle()) }.accessibilityLabel("Acrescentar páginas")
            }.padding(.horizontal, 12).frame(height: 44)
            Divider()
            ScrollViewReader { r in
                ScrollView {
                    let n = s.document?.pageCount ?? 0
                    if grid { LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 220), spacing: 20)], spacing: 22) { ForEach(0..<n, id: \.self) { cell($0) } }.padding(20) }
                    else { LazyVStack(spacing: 14) { ForEach(0..<n, id: \.self) { cell($0) } }.padding(.vertical, 14).padding(.horizontal, 12) }
                }.onChange(of: s.page) { withAnimation { r.scrollTo(s.page) } }
            }
            if picking {
                Divider()
                HStack { let l = picked.sorted()
                    tool("Girar", "rotate.right") { s.turn(l, 90) }; tool("Extrair em novo PDF", "doc.badge.plus") { attempt { try s.extract(l, remove: false) }; done() }; tool("Remover", "trash", .red) { s.removePages(l); done() }
                }.disabled(picked.isEmpty).padding(6)
            }
        }
        .fileImporter(isPresented: Binding(get: { into != nil }, set: { if !$0 { Task { into = nil } } }), allowedContentTypes: [.pdf, .image], allowsMultipleSelection: true) { x in let at = into?.id ?? s.page + 1; attempt { try s.insert(try x.get(), at: at) } }
        .photosPicker(isPresented: Binding(get: { choosing != nil && photos.isEmpty }, set: { if !$0, photos.isEmpty { Task { try? await Task.sleep(for: .milliseconds(300)); if photos.isEmpty { choosing = nil } } } }), selection: $photos, matching: .images)
        .onChange(of: photos) { let l = photos, at = choosing ?? s.page + 1; guard !l.isEmpty else { return }; Task { var im: [UIImage] = []; for i in l { if let d = try? await i.loadTransferable(type: Data.self), let x = UIImage(data: d) { im.append(x) } }; s.insert(im, at: at); choosing = nil; photos = [] } }
        .sheet(item: $share) { ShareSheet(items: $0.urls) }
        .alert("PDF", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK", role: .cancel) {} } message: { Text(error ?? "") }
        .onChange(of: s.document?.pageCount) { picked = [] }
    }
    private func done() { withAnimation { picking = false; picked = [] } }
    private func attempt(_ f: () throws -> Void) { do { try f() } catch { self.error = error.localizedDescription } }
    private func tool(_ t: String, _ i: String, _ c: Color? = nil, _ f: @escaping () -> Void) -> some View { Button(action: f) { Group { if grid { Label(L(t), systemImage: i) } else { Image(systemName: i) } }.font(.body.weight(.medium)).frame(maxWidth: .infinity, minHeight: 40).foregroundStyle(c ?? p.text).contentShape(Rectangle()) }.buttonStyle(.plain).hoverEffect(.highlight).accessibilityLabel(Text(L(t))) }

    private func cell(_ i: Int) -> some View {
        let on = picking ? picked.contains(i) : s.page == i
        return Button { if picking { if picked.remove(i) == nil { picked.insert(i) } } else { s.go(i); close?() } } label: {
            VStack(spacing: 6) {
                PageThumb(s: s, index: i).overlay(alignment: .topTrailing) { if picking { Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(on ? .white : p.dim, p.accent).padding(5) } }
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(on ? p.accent : p.text.opacity(0.14), lineWidth: on ? 3 : 1))
                Text(verbatim: "\(i + 1)").font(.caption.monospacedDigit().weight(on ? .bold : .regular)).foregroundStyle(on ? p.accent : p.dim)
            }.frame(maxWidth: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain).id(i).accessibilityLabel(L("página {0}", i + 1)).accessibilityAddTraits(on ? .isSelected : [])
        // Só a própria página se levanta ao segurar.
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 10)).contentShape(.dragPreview, RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .top) { if over == i { Capsule().fill(p.accent).frame(height: 4).offset(y: -9) } }
        .contextMenu { menu(i) }
        .draggable("gcp-page-\(i)")
        .dropDestination(for: String.self) { x, _ in over = nil; guard let f = x.first, f.hasPrefix("gcp-page-"), let a = Int(f.dropFirst(9)), a != i else { return false }; withAnimation { s.movePages([a], to: a < i ? i + 1 : i) }; return true } isTargeted: { over = $0 ? i : over == i ? nil : over }
    }
    @ViewBuilder private func menu(_ i: Int) -> some View {
        let n = s.document?.pageCount ?? 1
        ControlGroup { Button("Girar", systemImage: "rotate.right") { s.turn([i], 90) }; Button("Duplicar", systemImage: "plus.square.on.square") { s.duplicatePages([i]) }; Button("Copiar", systemImage: "doc.on.doc") { if let im = s.picture(i) { UIPasteboard.general.image = im; Busy.shared.say(L("Página copiada como imagem")) } } }
        Button("Extrair em novo PDF", systemImage: "doc.badge.plus") { attempt { try s.extract([i], remove: false) } }
        if n > 1 { Button("Extrair e remover daqui", systemImage: "scissors") { attempt { try s.extract([i], remove: true) } } }
        Menu("Acrescentar depois desta", systemImage: "plus.rectangle.portrait") { add(at: i + 1) }
        Menu("Mover", systemImage: "arrow.up.arrow.down") {
            Button("Para o início", systemImage: "arrow.up.to.line") { s.movePages([i], to: 0) }.disabled(i == 0); Button("Para cima", systemImage: "arrow.up") { s.movePages([i], to: i - 1) }.disabled(i == 0)
            Button("Para baixo", systemImage: "arrow.down") { s.movePages([i], to: i + 2) }.disabled(i == n - 1); Button("Para o fim", systemImage: "arrow.down.to.line") { s.movePages([i], to: n) }.disabled(i == n - 1)
        }
        Button("Editar esta página", systemImage: "character.cursor.ibeam") { s.go(i); s.tool = .edit; close?() }
        Button("Compartilhar página", systemImage: "square.and.arrow.up") { attempt { let d = PDFDocument(); if let c = s.document?.page(at: i)?.copy() as? PDFPage { d.insert(c, at: 0) }; let u = try TempFolder.make().appendingPathComponent((s.entry.name as NSString).deletingPathExtension + " - " + L("página {0}", i + 1) + ".pdf"); try PDFEngine.write(d, u); share = SharePayload(urls: [u]) } }
        Button("Selecionar páginas", systemImage: "checkmark.circle") { withAnimation { picking = true; picked = [i] } }
        Divider(); Button("Remover página", systemImage: "trash", role: .destructive) { withAnimation { s.removePages([i]) } }.disabled(n < 2)
    }
    @ViewBuilder private func add(at i: Int) -> some View {
        Button("Página em branco", systemImage: "doc") { withAnimation { s.blank(at: i) } }
        Button("PDF ou imagem dos arquivos", systemImage: "folder") { into = Into(id: i) }
        Button("Fotos", systemImage: "photo.on.rectangle") { choosing = i }
        if UIPasteboard.general.hasImages { Button("Colar imagem", systemImage: "doc.on.clipboard") { if let im = UIPasteboard.general.image { s.insert([im], at: i) } } }
    }
}
private struct PageThumb: View {
    @ObservedObject var s: PDFSession; let index: Int
    @State private var image: UIImage?
    var body: some View {
        let q = s.document?.page(at: index), z = q.map(PDFEngine.size) ?? CGSize(width: 3, height: 4)
        ZStack { Color.white; if let image { Image(uiImage: image).resizable() } }.aspectRatio(max(0.2, z.width / max(1, z.height)), contentMode: .fit).frame(maxHeight: 210).clipShape(RoundedRectangle(cornerRadius: 7))
            .task(id: "\(q.map { "\(ObjectIdentifier($0).hashValue)" } ?? "")|\(q?.rotation ?? 0)|\(s.stamp)") { if image != nil { try? await Task.sleep(for: .milliseconds(250)) }; if !Task.isCancelled, let q { image = q.thumbnail(of: CGSize(width: 320, height: 420), for: .cropBox) } }
    }
}
