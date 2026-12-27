import SwiftUI
import UIKit

/// Imagem com pinça, arraste e toque duplo (UIScrollView: física nativa). Refaz em alta ao ampliar.
struct ZoomableImage: UIViewRepresentable {
    let url: URL
    var onSingleTap: () -> Void = {}

    func makeCoordinator() -> Coord { Coord() }
    func makeUIView(context: Context) -> Scroll {
        let s = Scroll()
        s.delegate = context.coordinator
        s.maximumZoomScale = 12
        s.showsHorizontalScrollIndicator = false; s.showsVerticalScrollIndicator = false
        s.backgroundColor = .clear
        s.image.contentMode = .scaleAspectFit
        s.addSubview(s.image)
        let two = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coord.double(_:)))
        two.numberOfTapsRequired = 2
        let one = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coord.single))
        one.require(toFail: two)
        s.addGestureRecognizer(two); s.addGestureRecognizer(one)
        context.coordinator.scroll = s
        return s
    }
    func updateUIView(_ s: Scroll, context: Context) {
        context.coordinator.tap = onSingleTap
        guard context.coordinator.url != url else { return }
        context.coordinator.url = url
        context.coordinator.load(max: 2400)
    }
    static func dismantleUIView(_ s: Scroll, coordinator: Coord) { coordinator.task?.cancel() }

    final class Scroll: UIScrollView {
        let image = UIImageView()
        private var last = CGSize.zero
        override func layoutSubviews() {
            super.layoutSubviews()
            if bounds.size != last { last = bounds.size; zoomScale = 1; image.frame = bounds; contentSize = bounds.size }
            // Só captura o arraste quando ampliada; senão o carrossel troca de foto.
            panGestureRecognizer.isEnabled = zoomScale > 1.01
        }
    }
    @MainActor final class Coord: NSObject, UIScrollViewDelegate {
        weak var scroll: Scroll?
        var url: URL?, tap: () -> Void = {}, task: Task<Void, Never>?, loaded: CGFloat = 0
        func load(max: CGFloat) {
            guard let url else { return }
            loaded = max
            task?.cancel()
            task = Task { [weak self] in
                let img = await Task.detached(priority: .userInitiated) { ThumbStore.image(url, max: max) }.value
                guard !Task.isCancelled, let self, self.url == url, let img else { return }
                self.scroll?.image.image = UIImage(cgImage: img)
            }
        }
        func viewForZooming(in s: UIScrollView) -> UIView? { scroll?.image }
        func scrollViewDidZoom(_ s: UIScrollView) { s.panGestureRecognizer.isEnabled = s.zoomScale > 1.01 }
        func scrollViewDidEndZooming(_ s: UIScrollView, with view: UIView?, atScale scale: CGFloat) { if scale > 2, loaded < 9000 { load(max: 9000) } }
        @objc func single() { tap() }
        @objc func double(_ g: UITapGestureRecognizer) {
            guard let s = scroll else { return }
            if s.zoomScale > 1.05 { s.setZoomScale(1, animated: true) } else {
                let c = g.location(in: s.image), w = s.bounds.width / 3, h = s.bounds.height / 3
                s.zoom(to: CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h), animated: true)
            }
        }
    }
}

/// Visualizador: deslizar troca de item, tira de miniaturas, marcações, rostos e atalhos de teclado.
struct MediaViewer: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var app = AppState.shared
    @State private var chrome = true
    @State private var tagging = false
    @State private var showInfo = false
    @AppStorage("viewer.strip") private var strip = true
    @Environment(\.palette) private var p
    @FocusState private var focused: Bool

    private var list: [MediaItem] {
        if !app.loose.isEmpty { return app.loose }
        let l = app.visible.filter { $0.kind != .audio }
        if let v = app.viewing, !l.contains(where: { $0.id == v.id }) { return [v] + l }
        return l
    }

    var body: some View {
        if let current = app.viewing {
            VStack(spacing: 0) {
                if chrome { top(current) }
                TabView(selection: Binding(get: { current.id }, set: { id in if let i = library.item(id) { app.viewing = i } })) {
                    ForEach(list) { item in
                        page(item, active: item.id == current.id).tag(item.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .disabled(false)
                if chrome { bottom(current) }
            }
            .background((chrome ? p.deep : .black).ignoresSafeArea())
            .statusBarHidden(!chrome)
            .focusable().focusEffectDisabled().focused($focused).onAppear { focused = true }
            .onKeyPress(.leftArrow) { step(-1); return .handled }
            .onKeyPress(.rightArrow) { step(1); return .handled }
            .onKeyPress(.escape) { app.viewing = nil; return .handled }
            .onKeyPress(.space) { app.tool = .slideshow(list, list.firstIndex(of: current) ?? 0); return .handled }
            .onKeyPress(characters: CharacterSet(charactersIn: "012345pxu")) { key in shortcut(key.characters, current); return .handled }
            .sheet(isPresented: $showInfo) { InfoSheet(item: current, library: library).themed() }
        }
    }

    @ViewBuilder private func page(_ item: MediaItem, active: Bool) -> some View {
        if item.kind == .video {
            if active { VideoViewer(item: item, library: library, openFilm: { app.viewing = nil; app.tab = .film }) } else { MediaThumbnail(item: item, url: library.file(for: item), fit: true) }
        } else if item.isAnimated || ["webp", "heics", "png"].contains(item.ext) && AnimatedFrames(library.file(for: item)) != nil {
            AnimatedImageView(url: library.file(for: item)).onTapGesture { withAnimation { chrome.toggle() } }
        } else {
            ZStack {
                ZoomableImage(url: library.file(for: item)) { if !tagging { withAnimation { chrome.toggle() } } }.allowsHitTesting(!tagging)
                if tagging && active { FaceTagOverlay(item: item, library: library) }
            }
            .accessibilityLabel(item.originalName)
        }
    }

    private func step(_ d: Int) {
        guard let v = app.viewing, let i = list.firstIndex(where: { $0.id == v.id }), list.indices.contains(i + d) else { return }
        withAnimation { app.viewing = list[i + d] }
    }
    private func shortcut(_ c: String, _ item: MediaItem) {
        library.editDetails(item) { d in
            if let n = Int(c) { d.stars = n } else if c == "p" { d.flag = .pick } else if c == "x" { d.flag = .reject } else { d.flag = nil }
        }
    }

    private func top(_ i: MediaItem) -> some View {
        HStack(spacing: 6) {
            Button("Voltar", systemImage: "chevron.left") { app.viewing = nil }.frame(width: 44, height: 44).keyboardShortcut("g", modifiers: [])
            VStack(alignment: .leading, spacing: 1) {
                Text(i.originalName).font(.subheadline.bold()).lineLimit(1)
                Text(library.details(for: i).recordedAt?.formatted(date: .abbreviated, time: .shortened) ?? "").font(.caption2).foregroundStyle(p.dim)
            }
            Spacer()
            Button { app.tool = .assistant } label: { Label("Assistente", systemImage: "sparkles").font(.footnote.weight(.semibold)).padding(.horizontal, 13).frame(height: 34).foregroundStyle(.white).background(LinearGradient(colors: [Color(hex: 0x4a5be0), Color(hex: 0xb04fc4)], startPoint: .leading, endPoint: .trailing), in: Capsule()) }.buttonStyle(.plain).hoverEffect(.lift)
            if i.kind == .photo {
                if library.entry(i) == nil { Button("Pessoas", systemImage: tagging ? "person.crop.square.badge.checkmark" : "person.crop.square") { tagging.toggle() }.frame(width: 44, height: 44).foregroundStyle(tagging ? p.accent : p.text) }
                Button("Editar", systemImage: "slider.horizontal.3") { app.tool = .edit(i) }.frame(width: 44, height: 44).keyboardShortcut("e", modifiers: [])
            }
            if let e = library.entry(i) { Menu("Ferramentas", systemImage: "wand.and.stars") { ContextMenuTools(files: [e]) { app.viewing = nil } }.frame(width: 44, height: 44) }
            Button("Compartilhar", systemImage: "square.and.arrow.up") { app.share([i]) }.frame(width: 44, height: 44)
            Menu {
                Button("Apresentação", systemImage: "play") { app.tool = .slideshow(list, list.firstIndex(of: i) ?? 0) }
                Button("Informações", systemImage: "info.circle") { showInfo = true }
                if i.kind == .photo {
                    Button("Imprimir", systemImage: "printer") { app.tool = .print([i]) }
                    if library.entry(i) == nil { Button("Colagem", systemImage: "rectangle.3.offgrid") { app.tool = .collage([i]) } }
                }
                Toggle("Tira de miniaturas", isOn: $strip)
                if let e = library.entry(i) {
                    Button("Adicionar à biblioteca", systemImage: "plus.square.on.square") { app.viewing = nil; Explorer.shared.toMedia([e]) }
                    Button("Excluir", systemImage: "trash", role: .destructive) { app.viewing = nil; Explorer.shared.remove([e]) }
                } else { ItemMenu(item: i, library: library, rename: { showInfo = true }) }
            } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }.accessibilityLabel("Mais ações")
        }
        .labelStyle(.iconOnly).font(.title3).padding(.horizontal, 8).background(p.panel)
    }

    private func bottom(_ i: MediaItem) -> some View {
        let d = library.details(for: i)
        return VStack(spacing: 4) {
            if library.entry(i) == nil { HStack(spacing: 10) {
                StarRow(value: d.stars) { n in library.editDetails(i) { $0.stars = $0.stars == n ? 0 : n } }
                Spacer(minLength: 0)
                Button("Escolhida", systemImage: d.flag == .pick ? "flag.fill" : "flag") { library.editDetails(i) { $0.flag = $0.flag == .pick ? nil : .pick } }.foregroundStyle(d.flag == .pick ? p.accent : p.dim)
                Button("Rejeitada", systemImage: d.flag == .reject ? "xmark.circle.fill" : "xmark.circle") { library.editDetails(i) { $0.flag = $0.flag == .reject ? nil : .reject } }.foregroundStyle(d.flag == .reject ? .red : p.dim)
                Menu {
                    ForEach(ColorLabel.allCases) { l in Button(L(l.name)) { library.editDetails(i) { $0.label = l } } }
                    Button("Sem cor") { library.editDetails(i) { $0.label = nil } }
                } label: { Circle().fill(d.label.map { Color(hex: $0.hex) } ?? p.surface).stroke(p.dim).frame(width: 22, height: 22) }.accessibilityLabel("Rótulo de cor")
            }.labelStyle(.iconOnly).font(.title3).buttonStyle(.plain).padding(.horizontal, 14).frame(height: 42) }
            if !d.caption.isEmpty { Text(d.caption).font(.footnote).foregroundStyle(p.dim).padding(.horizontal) }
            if strip && list.count > 1 {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 4) {
                            ForEach(list) { t in
                                Button { app.viewing = t } label: {
                                    MediaThumbnail(item: t, url: library.file(for: t)).frame(width: 52, height: 52).clipShape(RoundedRectangle(cornerRadius: 5))
                                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(t.id == i.id ? p.accent : .clear, lineWidth: 3))
                                }.buttonStyle(.plain).id(t.id).accessibilityLabel(t.originalName)
                            }
                        }.padding(.horizontal, 8)
                    }.frame(height: 58)
                    .onAppear { proxy.scrollTo(i.id, anchor: .center) }
                    .onChange(of: i.id) { withAnimation { proxy.scrollTo(i.id, anchor: .center) } }
                }
            }
        }.padding(.vertical, 6).background(p.panel)
    }
}

/// Informações completas: arquivo, câmera, organização, legenda.
struct InfoSheet: View {
    let item: MediaItem
    @ObservedObject var library: MediaLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var caption: String
    @State private var name: String
    @State private var exif: [(String, String)] = []
    init(item: MediaItem, library: MediaLibrary) {
        self.item = item; self.library = library
        _caption = State(initialValue: library.details(for: item).caption); _name = State(initialValue: item.originalName)
    }

    var body: some View {
        let d = library.details(for: item)
        NavigationStack {
            Form {
                Section("Arquivo") {
                    if item.folder == nil, library.entry(item) == nil { TextField("Nome", text: $name).onSubmit(saveName) } else { LabeledContent("Nome", value: item.originalName) }
                    if let s = d.size { LabeledContent("Tamanho", value: ByteCountFormatter.string(fromByteCount: Int64(s), countStyle: .file)) }
                    if let w = d.width, let h = d.height { LabeledContent("Resolução", value: "\(w) × \(h)") }
                    if let r = d.recordedAt { LabeledContent("Data", value: r.formatted(date: .long, time: .shortened)) }
                    if let f = item.folder, let folder = library.catalog.folders.first(where: { $0.id == f }) { LabeledContent("Pasta", value: folder.name + "/" + (item.path ?? "")) }
                }
                if !exif.isEmpty { Section("Câmera") { ForEach(exif, id: \.0) { LabeledContent(L($0.0), value: $0.1) } } }
                if let l = d.location {
                    Section("Localização") {
                        LabeledContent("Coordenadas", value: String(format: "%.5f, %.5f", l.latitude, l.longitude))
                        if let u = URL(string: "maps://?ll=\(l.latitude),\(l.longitude)&q=Foto") { Link("Abrir no Mapas", destination: u) }
                    }
                }
                if library.entry(item) == nil { Section("Organização") {
                    TextField("Legenda", text: $caption, axis: .vertical)
                    HStack { Text("Estrelas"); Spacer(); StarRow(value: d.stars) { n in library.editDetails(item) { $0.stars = $0.stars == n ? 0 : n } } }
                    ForEach(library.catalog.albums) { a in
                        Toggle(isOn: Binding(get: { library.details(for: item).albumIDs.contains(a.id) }, set: { on in library.editDetails(item) { if on { $0.albumIDs.insert(a.id) } else { $0.albumIDs.remove(a.id) } } })) {
                            Label(a.name, systemImage: a.icon ?? "bookmark.fill").foregroundStyle(Color(css: a.color ?? "#8b9cff"))
                        }
                    }
                }
                }
                let people = d.faces.compactMap { f in library.catalog.persons.first { $0.id == f.person }?.name } + d.people
                if !people.isEmpty { Section("Pessoas") { Text(people.joined(separator: ", ")) } }
            }
            .gcpForm().navigationTitle("Informações").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Concluir") { dismiss() } } }
            .onAppear { if item.kind == .photo { exif = Self.camera(library.file(for: item)) } }
            .onDisappear { save() }
        }
    }
    private func save() {
        saveName()
        if caption != library.details(for: item).caption { library.editDetails(item) { $0.caption = caption } }
    }
    private func saveName() { if !name.trimmingCharacters(in: .whitespaces).isEmpty, name != item.originalName { library.rename(item, to: name) } }

    static func camera(_ url: URL) -> [(String, String)] {
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any] else { return [] }
        let t = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:], e = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        var out: [(String, String)] = []
        let make = (t[kCGImagePropertyTIFFMake] as? String ?? "").trimmingCharacters(in: .whitespaces), model = (t[kCGImagePropertyTIFFModel] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let brand = make.split(separator: " ").first.map(String.init) ?? ""
        let cam = !brand.isEmpty && model.lowercased().hasPrefix(brand.lowercased()) ? model : [make, model].filter { !$0.isEmpty }.joined(separator: " ")
        if !cam.isEmpty { out.append(("Câmera", cam)) }
        if let l = e[kCGImagePropertyExifLensModel] as? String { out.append(("Lente", l)) }
        if let f = e[kCGImagePropertyExifFNumber] as? Double { out.append(("Abertura", String(format: "f/%.1f", f))) }
        if let x = e[kCGImagePropertyExifExposureTime] as? Double, x > 0 { out.append(("Velocidade", x < 1 ? "1/\(Int((1 / x).rounded())) s" : "\(x) s")) }
        if let iso = (e[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first { out.append(("ISO", "\(iso)")) }
        if let fl = e[kCGImagePropertyExifFocalLength] as? Double { out.append(("Distância focal", String(format: "%.0f mm", fl))) }
        if let sw = t[kCGImagePropertyTIFFSoftware] as? String { out.append(("Programa", sw)) }
        return out
    }
}
