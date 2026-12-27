import AVFoundation
import PhotosUI
import SwiftUI

/// Digitalizador completo: câmera com captura automática, revisão, filtros, recorte e PDF pesquisável.
struct ScanView: View {
    let folder: FolderRef
    @StateObject private var camera = ScanCamera()
    @ObservedObject private var s = ScanSession.shared
    @State private var live = ScanSession.shared.pages.isEmpty
    @State private var picks: [PhotosPickerItem] = []
    @State private var picking = false
    @State private var error: String?
    @State private var flash = false
    @AppStorage("scan.filter") private var filter = ScanFilter.auto
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    var body: some View {
        ZStack {
            if live { stage } else { ScanReview(folder: folder, camera: camera.state != .missing, more: { live = true }, pick: { picking = true }, close: { dismiss() }) }
            if flash { Color.white.ignoresSafeArea().allowsHitTesting(false) }
        }
        .photosPicker(isPresented: $picking, selection: $picks, matching: .images, preferredItemEncoding: .compatible)
        .onChange(of: picks) { let l = picks; if !l.isEmpty { picks = []; Task { for i in l { do { if let d = try await i.loadTransferable(type: Data.self) { try await s.add(d, filter: filter) } } catch { self.error = error.localizedDescription } }; live = false } } }
        .onAppear {
            camera.taken = { d in
                withAnimation(.easeOut(duration: 0.08)) { flash = true }; UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                let again = s.retaking != nil
                Task { withAnimation(.easeOut(duration: 0.25)) { flash = false }; do { try await s.add(d, filter: filter); if again { live = false } } catch { self.error = error.localizedDescription } }
            }
            camera.failed = { error = $0.localizedDescription }
            if live { camera.start() }
        }
        .onChange(of: live) { if live { camera.start() } else { camera.stop() } }
        .onChange(of: phase) { if phase == .active, live { camera.start() } else if phase == .background { camera.stop() } }
        .onDisappear { camera.stop() }
        .alert("Digitalização", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK", role: .cancel) {} } message: { Text(error ?? "") }
    }

    // MARK: Câmera

    private var stage: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if camera.state == .running || camera.state == .waiting { ScanPreview(camera: camera).ignoresSafeArea() }
            if camera.state == .denied || camera.state == .missing {
                VStack(spacing: 18) {
                    Image(systemName: "camera.fill").font(.system(size: 48)); Text(camera.state == .denied ? "Permita o uso da câmera" : "Câmera indisponível").font(.title2.bold())
                    Text(camera.state == .denied ? "Abra os Ajustes e ligue a Câmera para o GCP Explorer." : "Escolha fotos de documentos: a página é encontrada e corrigida do mesmo jeito.").multilineTextAlignment(.center).opacity(0.8).frame(maxWidth: 420)
                    if camera.state == .denied { Button("Abrir Ajustes") { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } }.buttonStyle(.gcpPrimary) }
                    Button("Escolher fotos", systemImage: "photo.on.rectangle") { picking = true }.buttonStyle(.gcpPrimary)
                }.padding()
            }
            VStack {
                HStack(spacing: 10) {
                    round("xmark", "Fechar") { if s.retaking != nil { s.retaking = nil; live = false } else if s.pages.isEmpty { dismiss() } else { live = false } }
                    Spacer()
                    if camera.state == .running {
                        if camera.hasTorch { round(camera.torch ? "bolt.fill" : "bolt.slash.fill", "Lanterna", camera.torch) { camera.torch.toggle() } }
                        Button { camera.auto.toggle() } label: { Label(camera.auto ? "Automático" : "Manual", systemImage: camera.auto ? "a.circle.fill" : "hand.tap.fill").font(.subheadline.weight(.semibold)).padding(.horizontal, 16).frame(height: 46).background(.black.opacity(0.55), in: Capsule()) }
                    }
                    Menu { Picker("Filtro", selection: $filter) { ForEach(ScanFilter.allCases) { Text(L($0.name)).tag($0) } } } label: { Image(systemName: "camera.filters").font(.body.weight(.semibold)).frame(width: 46, height: 46).background(.black.opacity(0.55), in: Circle()) }.accessibilityLabel("Filtro inicial")
                }
                Spacer()
                if camera.state == .running { Text(L(s.retaking != nil ? "Refaça esta página" : camera.hint.rawValue)).font(.subheadline.weight(.semibold)).padding(.horizontal, 18).padding(.vertical, 10).background(.black.opacity(0.6), in: Capsule()).padding(.bottom, 14).accessibilityAddTraits(.updatesFrequently) }
                HStack {
                    round("photo.on.rectangle", "Escolher fotos") { picking = true }.frame(maxWidth: .infinity)
                    Button { camera.shoot() } label: {
                        ZStack { Circle().stroke(.white.opacity(0.4), lineWidth: 5); Circle().trim(from: 0, to: camera.steady).stroke(Color(hex: 0x8b9cff), style: StrokeStyle(lineWidth: 5, lineCap: .round)).rotationEffect(.degrees(-90)); Circle().fill(.white).padding(9).scaleEffect(camera.shooting ? 0.85 : 1) }.frame(width: 82, height: 82)
                    }.disabled(camera.state != .running || camera.shooting).opacity(camera.state == .running ? 1 : 0.3).accessibilityLabel("Fotografar")
                    Group {
                        if let p = s.pages.last {
                            Button { live = false } label: { ScanImage(page: p, side: 300).frame(width: 58, height: 74).clipShape(RoundedRectangle(cornerRadius: 9)).overlay(RoundedRectangle(cornerRadius: 9).stroke(.white, lineWidth: 2)).overlay(alignment: .topTrailing) { Text("\(s.pages.count)").font(.caption.bold()).padding(7).background(Color(hex: 0x4f5ee8), in: Circle()).offset(x: 11, y: -11) } }.accessibilityLabel(Text(L("Revisar {0} páginas", s.pages.count)))
                        } else { Color.clear.frame(width: 58, height: 74) }
                    }.frame(maxWidth: .infinity)
                }.frame(maxWidth: 560)
            }.padding(18)
        }.foregroundStyle(.white).environment(\.colorScheme, .dark)
    }
    private func round(_ i: String, _ t: String, _ on: Bool = false, _ f: @escaping () -> Void) -> some View { Button(action: f) { Image(systemName: i).font(.body.weight(.semibold)).foregroundStyle(on ? Color.yellow : .white).frame(width: 46, height: 46).background(.black.opacity(0.55), in: Circle()) }.accessibilityLabel(Text(L(t))) }
}

struct ScanImage: View {
    let page: ScanPage, side: Int
    @State private var image: UIImage?
    var body: some View {
        ZStack { if let image { Image(uiImage: image).resizable().scaledToFit() } else { ProgressView() } }
            .task(id: page.key) { let i = await ScanImages.shared.get(page, ScanSession.shared.dir, side); if !Task.isCancelled { image = i } }
    }
}

// MARK: Revisão

struct ScanReview: View {
    let folder: FolderRef, camera: Bool, more: () -> Void, pick: () -> Void, close: () -> Void
    @ObservedObject private var s = ScanSession.shared
    @Environment(\.palette) private var p
    @AppStorage("scan.filter") private var preferred = ScanFilter.auto
    @State private var cropping: ScanPage?
    @State private var saving = false
    @State private var leaving = false
    @State private var adjusting = false
    @State private var text: ScanText?
    @State private var reading = false
    private struct ScanText: Identifiable { let id = UUID(), text: String }
    var body: some View {
        NavigationStack {
            Group {
                if s.pages.isEmpty {
                    ContentUnavailableView { Label("Nenhuma página", systemImage: "doc.viewfinder") } description: { Text("Fotografe ou escolha imagens de documentos.") } actions: { HStack { if camera { Button("Abrir câmera", action: more).buttonStyle(.gcpPrimary) }; Button("Escolher fotos", action: pick).buttonStyle(.gcp) } }
                } else {
                    VStack(spacing: 0) {
                        TabView(selection: $s.current) { ForEach(s.pages) { g in ScanImage(page: g, side: 1800).shadow(color: .black.opacity(0.18), radius: 10, y: 4).padding(18).tag(Optional(g.id)).accessibilityLabel(Text(L("Página {0}", (s.pages.firstIndex(of: g) ?? 0) + 1))) } }.tabViewStyle(.page(indexDisplayMode: .never))
                        if adjusting { sliders }
                        filters; tools; strip
                    }
                }
            }
            .background(p.background).navigationTitle(L("{0} páginas", s.pages.count)).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Fechar") { if s.pages.isEmpty { close() } else { leaving = true } } }
                ToolbarItem(placement: .confirmationAction) { Button("Salvar") { saving = true }.bold().disabled(s.pages.isEmpty || s.working > 0) }
            }
            .confirmationDialog("O que fazer com estas páginas?", isPresented: $leaving, titleVisibility: .visible) { Button("Guardar e continuar depois") { close() }; Button("Descartar", role: .destructive) { s.clear(); close() } }
        }
        .fullScreenCover(item: $cropping) { g in ScanCrop(page: g) { q in s.update(g.id) { $0.quad = q } }.themed() }
        .sheet(isPresented: $saving) { ScanSave(folder: folder) { close() }.themed() }
        .sheet(item: $text) { t in NavigationStack { ScrollView { Text(t.text.isEmpty ? L("Nenhum texto encontrado.") : t.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding() }.navigationTitle("Texto").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { text = nil } }; ToolbarItem(placement: .confirmationAction) { Button("Copiar") { UIPasteboard.general.string = t.text; text = nil }.disabled(t.text.isEmpty) } } }.themed() }
        .overlay { if reading { ProgressView().controlSize(.large).padding(30).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18)) } }
    }
    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                if let g = s.page {
                    ForEach(ScanFilter.allCases) { f in
                        Button { s.update(g.id) { $0.filter = f }; preferred = f } label: {
                            VStack(spacing: 5) { ScanImage(page: { var x = g; x.filter = f; return x }(), side: 260).frame(width: 66, height: 78).clipShape(RoundedRectangle(cornerRadius: 9)).overlay(RoundedRectangle(cornerRadius: 9).stroke(g.filter == f ? p.accent : p.text.opacity(0.15), lineWidth: g.filter == f ? 3 : 1)); Text(L(f.name)).font(.caption2.weight(g.filter == f ? .bold : .regular)).lineLimit(1) }.frame(minWidth: 78)
                        }.buttonStyle(.plain).accessibilityAddTraits(g.filter == f ? .isSelected : [])
                    }
                }
            }.padding(.horizontal, 16).padding(.vertical, 8).frame(maxWidth: .infinity)
        }.background(p.panel)
    }
    private var sliders: some View {
        VStack(spacing: 4) { slide("sun.max", "Brilho", \.light); slide("circle.lefthalf.filled", "Contraste", \.contrast) }.frame(maxWidth: 560).padding(.horizontal, 20).padding(.vertical, 8)
    }
    private func slide(_ i: String, _ t: String, _ k: WritableKeyPath<ScanPage, Double>) -> some View {
        HStack { Image(systemName: i).frame(width: 28); Slider(value: Binding(get: { s.page?[keyPath: k] ?? 0 }, set: { v in if let c = s.current { s.update(c) { $0[keyPath: k] = (v * 20).rounded() / 20 } } }), in: -1...1).accessibilityLabel(Text(L(t))) }
    }
    private var tools: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                tool("crop", "Recortar") { cropping = s.page }
                tool("rotate.right", "Girar") { if let c = s.current { s.update(c) { $0.turns = ($0.turns + 1) % 4 } } }
                tool("slider.horizontal.3", "Ajustar", adjusting) { withAnimation { adjusting.toggle() } }
                tool("square.on.square", "Aplicar a todas") { if let g = s.page { for i in s.pages.indices { s.pages[i].filter = g.filter; s.pages[i].light = g.light; s.pages[i].contrast = g.contrast }; Busy.shared.say(L("Filtro aplicado a todas as páginas")) } }
                if camera { tool("arrow.triangle.2.circlepath.camera", "Refazer") { s.retaking = s.current; more() } }
                tool("text.viewfinder", "Ler texto") { read() }
                tool("chevron.left", "Mover antes") { if let c = s.current { withAnimation { s.move(c, by: -1) } } }
                tool("chevron.right", "Mover depois") { if let c = s.current { withAnimation { s.move(c, by: 1) } } }
                tool("trash", "Excluir") { if let c = s.current { withAnimation { s.remove(c) } } }
            }.padding(.horizontal, 12).frame(maxWidth: .infinity)
        }.background(p.panel)
    }
    private func tool(_ i: String, _ t: String, _ on: Bool = false, _ f: @escaping () -> Void) -> some View { Button(action: f) { VStack(spacing: 5) { Image(systemName: i).font(.title3).frame(height: 24); Text(L(t)).font(.caption2) }.foregroundStyle(on ? p.accent : p.text).frame(minWidth: 76, minHeight: 58).contentShape(Rectangle()) }.buttonStyle(.plain).hoverEffect(.highlight) }
    private var strip: some View {
        ScrollViewReader { r in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(Array(s.pages.enumerated()), id: \.element.id) { n, g in
                        Button { withAnimation { s.current = g.id } } label: {
                            ScanImage(page: g, side: 260).frame(width: 62, height: 82).background(p.surface).clipShape(RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).stroke(s.current == g.id ? p.accent : p.text.opacity(0.15), lineWidth: s.current == g.id ? 3 : 1))
                                .overlay(alignment: .bottomTrailing) { Text("\(n + 1)").font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2).background(.regularMaterial, in: Capsule()).padding(4) }
                        }.buttonStyle(.plain).id(g.id).accessibilityLabel(Text(L("Página {0}", n + 1)))
                            .draggable(g.id.uuidString).dropDestination(for: String.self) { l, _ in guard let i = l.first.flatMap(UUID.init(uuidString:)) else { return false }; withAnimation { s.move(i, before: g.id) }; return true }
                    }
                    if s.working > 0 { ProgressView().frame(width: 62, height: 82) }
                    Menu { if camera { Button("Câmera", systemImage: "camera", action: more) }; Button("Escolher fotos", systemImage: "photo.on.rectangle", action: pick) } label: { Image(systemName: "plus").font(.title2).frame(width: 62, height: 82).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(p.accent.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))) }.accessibilityLabel("Adicionar páginas")
                }.padding(.horizontal, 16).padding(.vertical, 10).frame(maxWidth: .infinity)
            }.onChange(of: s.current) { withAnimation { r.scrollTo(s.current, anchor: .center) } }
        }.background(p.panel)
    }
    private func read() {
        guard let g = s.page else { return }; reading = true; let d = s.dir
        Task { do { text = ScanText(text: try await Task.detached { try ScanEngine.text([g], in: d) { _ in } }.value) } catch { Busy.shared.say(error.localizedDescription) }; reading = false }
    }
}

// MARK: Recorte

struct ScanCrop: View {
    let page: ScanPage, done: (ScanQuad) -> Void
    @State private var q: ScanQuad
    @State private var image: UIImage?
    @State private var held: Int?
    @State private var from: ScanQuad?
    @Environment(\.dismiss) private var dismiss
    init(page: ScanPage, done: @escaping (ScanQuad) -> Void) { self.page = page; self.done = done; _q = State(initialValue: page.quad) }
    var body: some View {
        NavigationStack {
            GeometryReader { g in
                if let image {
                    let k = min((g.size.width - 60) / image.size.width, (g.size.height - 60) / image.size.height), z = CGSize(width: image.size.width * k, height: image.size.height * k), o = CGPoint(x: (g.size.width - z.width) / 2, y: (g.size.height - z.height) / 2)
                    let at: (CGPoint) -> CGPoint = { CGPoint(x: o.x + $0.x * z.width, y: o.y + $0.y * z.height) }
                    ZStack {
                        Image(uiImage: image).resizable().frame(width: z.width, height: z.height).position(x: g.size.width / 2, y: g.size.height / 2)
                        Path { p in p.addRect(CGRect(origin: o, size: z)); p.addLines(q.points.map(at)); p.closeSubpath() }.fill(.black.opacity(0.5), style: FillStyle(eoFill: true))
                        Path { p in p.addLines(q.points.map(at)); p.closeSubpath() }.stroke(color, lineWidth: 2.5)
                        ForEach(0..<8, id: \.self) { i in handle(i, at(spot(i)), z) }
                        if let h = held, h < 4 { loupe(image, q.points[h]).position(x: q.points[h].x < 0.5 ? g.size.width - 80 : 80, y: 80) }
                    }.coordinateSpace(name: "recorte")
                } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .background(Color.black.ignoresSafeArea()).navigationTitle("Recortar").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Concluir") { done(q); dismiss() }.bold().disabled(!q.convex) }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("Detectar página", systemImage: "viewfinder") { guard let cg = image?.cgImage else { return }; Task { if let n = await Task.detached(operation: { ScanEngine.detect(cg) }).value { withAnimation { q = n } } else { Busy.shared.say(L("Nenhuma página encontrada. Ajuste os cantos.")) } } }.labelStyle(.titleAndIcon)
                    Spacer(); Button("Foto inteira", systemImage: "arrow.up.left.and.arrow.down.right") { withAnimation { q = .full } }.labelStyle(.titleAndIcon)
                }
            }
        }.preferredColorScheme(.dark)
        .task { let u = ScanSession.shared.dir.appendingPathComponent(page.file); image = await Task.detached { ScanEngine.load(u, 1600).map { UIImage(cgImage: $0) } }.value }
    }
    private var color: Color { q.convex ? Color(hex: 0x8b9cff) : .red }
    /// 0 a 3: cantos; 4 a 7: meio de cada lado.
    private func spot(_ i: Int) -> CGPoint { let p = q.points; if i < 4 { return p[i] }; let a = p[i - 4], b = p[(i - 3) % 4]; return CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
    private func handle(_ i: Int, _ at: CGPoint, _ z: CGSize) -> some View {
        Circle().fill(i < 4 ? AnyShapeStyle(.white) : AnyShapeStyle(color)).overlay(Circle().stroke(color, lineWidth: 3)).frame(width: i < 4 ? 24 : 16, height: i < 4 ? 24 : 16).frame(width: 54, height: 54).contentShape(Rectangle()).position(at)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("recorte")).onChanged { g in
                if from == nil { from = q; held = i }; guard let f = from else { return }
                let dx = g.translation.width / z.width, dy = g.translation.height / z.height; var p = f.points
                for k in i < 4 ? [i] : [i - 4, (i - 3) % 4] { p[k] = CGPoint(x: min(1, max(0, p[k].x + dx)), y: min(1, max(0, p[k].y + dy))) }
                q.points = p
            }.onEnded { _ in from = nil; held = nil })
            .accessibilityLabel(Text(L(i < 4 ? "Canto {0}" : "Lado {0}", i % 4 + 1)))
    }
    private func loupe(_ im: UIImage, _ c: CGPoint) -> some View {
        let w: CGFloat = 900, h = w * im.size.height / im.size.width
        return ZStack { Color.black; Image(uiImage: im).resizable().frame(width: w, height: h).offset(x: (0.5 - c.x) * w, y: (0.5 - c.y) * h); Image(systemName: "plus").font(.title2.weight(.light)).foregroundStyle(color) }.frame(width: 130, height: 130).clipShape(Circle()).overlay(Circle().stroke(.white, lineWidth: 3)).allowsHitTesting(false)
    }
}

// MARK: Salvar

struct ScanSave: View {
    @State var folder: FolderRef
    let done: () -> Void
    private enum Format: String, CaseIterable, Identifiable { case search, pdf, images, text; var id: Self { self }; var name: String { switch self { case .search: "PDF pesquisável (OCR)"; case .pdf: "PDF simples"; case .images: "Imagens JPG"; case .text: "Só o texto (TXT)" } } }
    @State private var name = L("Digitalização") + " " + Date().formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))h\(minute: .twoDigits)", timeZone: .current, calendar: .current))
    @AppStorage("scan.format") private var format = Format.search
    @AppStorage("scan.layout") private var layout = ScanEngine.Layout.auto
    @AppStorage("scan.quality") private var quality = 1
    @State private var picking = false
    @State private var progress: Double?
    @State private var error: String?
    @State private var task: Task<Void, Never>?
    @ObservedObject private var s = ScanSession.shared
    @Environment(\.dismiss) private var dismiss
    init(folder: FolderRef, done: @escaping () -> Void) { _folder = State(initialValue: folder); self.done = done }
    var body: some View {
        NavigationStack {
            Form {
                Section { TextField("Nome", text: $name).autocorrectionDisabled(); Button { picking = true } label: { LabeledContent("Salvar em", value: folder.path.isEmpty ? Places.shared.title(folder.source) : folder.name) } }
                Section {
                    Picker("Formato", selection: $format) { ForEach(Format.allCases) { Text(L($0.name)).tag($0) } }
                    if format == .search || format == .pdf { Picker("Tamanho da página", selection: $layout) { ForEach(ScanEngine.Layout.allCases) { Text(L($0.name)).tag($0) } } }
                    if format != .text { Picker("Qualidade", selection: $quality) { Text("Menor arquivo").tag(0); Text("Equilibrada").tag(1); Text("Alta").tag(2) } }
                } footer: { if format == .search { Text("O texto é reconhecido neste aparelho, sem internet.") } }
                if let progress { Section { ProgressView(value: progress) { Text("Preparando páginas") } } }
                if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            }.gcpForm().disabled(progress != nil).navigationTitle("Salvar digitalização").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { task?.cancel(); dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button("Salvar", action: go).bold().disabled(progress != nil || name.trimmingCharacters(in: .whitespaces).isEmpty) } }
        }.sheet(isPresented: $picking) { FolderPickerSheet(title: "Escolher") { folder = $0 }.themed() }.interactiveDismissDisabled(progress != nil)
    }
    private func go() {
        progress = 0; error = nil
        let pages = s.pages, src = s.dir, n = FileNames.safe(name), f = format, l = layout, q = quality, to = folder
        let report: ProgressReport = { v in Task { @MainActor in progress = v } }
        task = Task {
            do {
                let d = try TempFolder.make()
                let w = Task.detached(priority: .userInitiated) { () throws -> [URL] in
                    switch f {
                    case .search, .pdf: let u = d.appendingPathComponent(n + ".pdf"); try ScanEngine.pdf(pages, in: src, to: u, layout: l, quality: q, ocr: f == .search, progress: report); return [u]
                    case .text: let u = d.appendingPathComponent(n + ".txt"); try Data(ScanEngine.text(pages, in: src, progress: report).utf8).write(to: u); return [u]
                    case .images:
                        var out: [URL] = []
                        for (i, p) in pages.enumerated() { try Task.checkCancellation(); try autoreleasepool { guard let j = ScanEngine.render(p, in: src, side: [1700, 2400, 3400][q])?.jpegData(compressionQuality: [0.55, 0.75, 0.9][q]) else { throw PDFEngine.Failure(L("Não foi possível preparar uma das páginas.")) }; let u = d.appendingPathComponent(pages.count == 1 ? n + ".jpg" : "\(n) \(i + 1).jpg"); try j.write(to: u); out.append(u) }; report(Double(i + 1) / Double(pages.count)) }
                        return out
                    }
                }
                let files = try await withTaskCancellationHandler { try await w.value } onCancel: { w.cancel() }
                // As páginas só saem do rascunho depois de gravadas no destino.
                try await Transfers.store(files, to: to); try? FileManager.default.removeItem(at: d)
                s.clear(); dismiss(); done(); Explorer.shared.show(to)
            } catch is CancellationError { progress = nil } catch { self.error = error.localizedDescription; progress = nil }
        }
    }
}
