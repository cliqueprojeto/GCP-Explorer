import SwiftUI

/// Editor de fotos: palco, ferramentas e painel (embaixo no iPhone, ao lado no iPad).
struct PhotoEditorView: View {
    let item: MediaItem
    @ObservedObject var library: MediaLibrary
    /// Ferramenta aberta ao entrar.
    var start = EditTool.adjust
    var body: some View { EditorRoot(item: item, library: library, start: start).id(item.id) }
}

private struct EditorRoot: View {
    @StateObject private var session: EditorSession
    @ObservedObject private var shelf = DevelopShelf.shared
    @AppStorage("editorPro") private var pro = false
    @AppStorage("editorPanelHeight") private var share = 0.42
    @State private var dragShare: Double?
    @State private var exporting = false
    @State private var reverting = false
    @State private var pasting = false
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    init(item: MediaItem, library: MediaLibrary, start: EditTool) {
        _session = StateObject(wrappedValue: { let s = EditorSession(item: item, library: library); s.tool = start; return s }())
    }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                bar
                if width == .regular && geo.size.width >= Roomy.width {
                    HStack(spacing: 0) {
                        rail(vertical: true)
                        EditorCanvas(session: session)
                        if session.tool != nil { panel.frame(width: min(380, geo.size.width * 0.42)) }
                    }
                } else {
                    EditorCanvas(session: session)
                    if session.tool != nil {
                        grip(geo.size.height)
                        panel.frame(height: geo.size.height * (dragShare ?? share))
                    }
                    rail(vertical: false)
                }
            }
        }
        .background(palette.background).foregroundStyle(palette.text)
        .onDisappear { session.close() }
        .onChange(of: phase) { _, p in if p != .active { session.save(); PhotoStateStore.flush() } }
        .sheet(isPresented: $exporting) { PhotoExportSheet(session: session).themed() }
        .sheet(isPresented: $pasting) { DevelopPasteSheet(session: session).themed().busyOverlay() }
        .confirmationDialog("Voltar ao original", isPresented: $reverting, titleVisibility: .visible) {
            Button("Voltar ao original", role: .destructive) { session.revert() }
        } message: { Text("Todos os ajustes, retoques e camadas desta foto saem. Dá para desfazer enquanto a foto estiver aberta.") }
    }

    private var bar: some View {
        HStack(spacing: 0) {
            Button("Fechar") { dismiss() }.keyboardShortcut(.cancelAction).padding(.horizontal, 12).frame(minHeight: 44)
            tools
            Button { exporting = true } label: { if width == .regular { Label("Exportar", systemImage: "square.and.arrow.up") } else { Image(systemName: "square.and.arrow.up") } }
                .buttonStyle(.gcpPrimary).keyboardShortcut("e", modifiers: .command).disabled(session.image == nil).accessibilityLabel(Text("Exportar")).padding(.horizontal, 10)
        }.frame(height: 52).background(palette.panel)
    }
    private var tools: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Picker("Modo", selection: $pro) { Text("Simples").tag(false); Text("Revelação").tag(true) }.pickerStyle(.segmented).frame(width: 190)
                icon("Desfazer", "arrow.uturn.backward", off: session.doc.history.isEmpty) { session.doc.undo() }.keyboardShortcut("z", modifiers: .command)
                icon("Refazer", "arrow.uturn.forward", off: session.doc.future.isEmpty) { session.doc.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
                icon("Antes e depois", session.split ? "square.split.2x1.fill" : "square.split.2x1", on: session.split) { session.split.toggle() }
                icon("Comparar com o original", "circle.lefthalf.filled", on: session.comparing) { session.comparing.toggle() }.keyboardShortcut("\\", modifiers: [])
                icon("Ajustar à tela", "arrow.up.left.and.arrow.down.right", off: session.zoom == 1) { withAnimation { session.zoom = 1; session.pan = .zero } }.keyboardShortcut("0", modifiers: .command)
                Menu {
                    Button("Copiar a revelação", systemImage: "doc.on.doc") { shelf.copied = session.s.transferable; Busy.shared.say(L("Revelação copiada")) }.keyboardShortcut("c", modifiers: [.command, .shift])
                    Button("Colar a revelação", systemImage: "doc.on.clipboard") { if let c = shelf.copied { session.edit { $0.paste(c) } } }.disabled(shelf.copied == nil).keyboardShortcut("v", modifiers: [.command, .shift])
                    Button("Colar em outras fotos…", systemImage: "square.stack") { shelf.copied = session.s.transferable; pasting = true }
                    Divider()
                    Button("Voltar ao original", systemImage: "arrow.counterclockwise", role: .destructive) { reverting = true }.disabled(!session.doc.dirty)
                } label: { Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44) }.accessibilityLabel(Text("Mais opções"))
            }.padding(.horizontal, 6)
        }
    }
    private func icon(_ t: String, _ i: String, on: Bool = false, off: Bool = false, _ f: @escaping () -> Void) -> some View {
        Button(action: f) { Image(systemName: i).font(.title3).frame(width: 44, height: 44).foregroundStyle(on ? palette.accent : palette.text).contentShape(Rectangle()) }
            .buttonStyle(.plain).disabled(off).opacity(off ? 0.35 : 1).accessibilityLabel(Text(L(t)))
    }
    private func rail(vertical: Bool) -> some View {
        ScrollViewReader { reader in ScrollView(vertical ? .vertical : .horizontal, showsIndicators: false) {
            let l = vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
            l {
                ForEach(EditTool.allCases) { t in
                    let on = session.tool == t
                    Button { session.tool = on ? nil : t } label: {
                        VStack(spacing: 4) { Image(systemName: t.icon).font(.system(size: 20)).frame(height: 24); Text(L(t.name)).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8) }
                            .frame(width: 76, height: 60).foregroundStyle(on ? palette.accent : palette.dim).background(on ? palette.selection : .clear).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(Text(L(t.name))).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .onAppear { reader.scrollTo(session.tool?.id) }
        }
        .frame(width: vertical ? 76 : nil, height: vertical ? nil : 60).background(palette.panel)
    }
    private func grip(_ h: CGFloat) -> some View {
        Capsule().fill(palette.dim).frame(width: 40, height: 5).frame(maxWidth: .infinity).frame(height: 22).background(palette.panel).contentShape(Rectangle())
            .gesture(DragGesture(coordinateSpace: .global).onChanged { g in dragShare = min(0.65, max(0.18, share - g.translation.height / h)) }.onEnded { _ in share = dragShare ?? share; dragShare = nil })
            .accessibilityLabel(Text("Altura do painel")).accessibilityAdjustableAction { share = min(0.65, max(0.18, share + ($0 == .increment ? 0.08 : -0.08))) }
    }
    private var panel: some View {
        ScrollView { VStack(alignment: .leading, spacing: 14) { content }.padding(14) }
            .id(session.tool).frame(maxWidth: .infinity).background(palette.panel).tint(palette.accent)
    }
    @ViewBuilder private var content: some View {
        switch session.tool {
        case .adjust: AdjustPanel(session: session, pro: pro)
        case .filters: FiltersPanel(session: session)
        case .crop: CropPanel(session: session)
        case .draw: DrawPanel(doc: session.doc)
        case .stickers: StickersPanel(doc: session.doc)
        case .comic: ComicPanel(session: session)
        case .remove: RemovePanel(session: session)
        case .retouch: RetouchPanel(session: session)
        case .vignette: VignettePanel(session: session)
        case .lens: LensPanel(session: session)
        case .layers: LayersPanel(doc: session.doc)
        case nil: EmptyView()
        }
    }
}

/// Aplica a revelação copiada em várias fotos da biblioteca.
struct DevelopPasteSheet: View {
    @ObservedObject var session: EditorSession
    @State private var chosen = Set<UUID>()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    private var photos: [MediaItem] { session.library.items.filter { $0.kind == .photo && $0.id != session.doc.item?.id } }
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 6)], spacing: 6) {
                    ForEach(photos) { p in
                        let on = chosen.contains(p.id)
                        Button { if on { chosen.remove(p.id) } else { chosen.insert(p.id) } } label: {
                            PasteThumb(url: session.library.file(for: p)).frame(height: 100).clipShape(RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).stroke(on ? palette.accent : .clear, lineWidth: 4))
                                .overlay(alignment: .topTrailing) { if on { Image(systemName: "checkmark.circle.fill").foregroundStyle(palette.accent).padding(6) } }
                        }.buttonStyle(.plain).accessibilityLabel(Text(p.originalName)).accessibilityAddTraits(on ? .isSelected : [])
                    }
                }.padding(10)
                if photos.isEmpty { ContentUnavailableView("Nenhuma outra foto na biblioteca", systemImage: "photo") }
            }
            .navigationTitle(Text("Colar em outras fotos")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Colar") { paste() }.disabled(chosen.isEmpty) }
            }
        }
    }
    private func paste() {
        guard let c = DevelopShelf.shared.copied else { return }
        var n = 0
        for id in chosen {
            do {
                var st = try PhotoStateStore.load(id) ?? PhotoState()
                st.develop.paste(c)
                PhotoStateStore.save(st, id) { e in Task { @MainActor in MediaLibrary.shared.error = e.localizedDescription } }
                n += 1
            } catch { session.library.error = error.localizedDescription }
        }
        Busy.shared.say(L("Revelação aplicada em {0} fotos.", n))
        dismiss()
    }
}
private struct PasteThumb: View {
    let url: URL
    @State private var image: CGImage?
    var body: some View {
        Color.gray.opacity(0.2).overlay { if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } }.clipped()
            .task { let u = url; image = try? await PhotoRenderer.work { try PhotoRenderer.develop(DevelopSettings(), url: u, maxPixel: 220) } }
    }
}
