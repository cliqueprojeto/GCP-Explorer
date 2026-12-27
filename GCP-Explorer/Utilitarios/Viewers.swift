import AVKit
import PDFKit
import QuickLook
import SwiftUI

struct TextFile {
    var text: String, encoding: String.Encoding
    static func read(_ u: URL) -> TextFile? {
        guard let d = try? Data(contentsOf: u, options: .mappedIfSafe), d.count < 8 << 20 else { return nil }
        if d.starts(with: [0xff, 0xfe]) || d.starts(with: [0xfe, 0xff]) { return String(data: d, encoding: .utf16).map { TextFile(text: $0, encoding: .utf16) } }
        for e in [String.Encoding.utf8, .windowsCP1252, .isoLatin1] { if let s = String(data: d, encoding: e) { return TextFile(text: s, encoding: e) } }
        return nil
    }
}

struct TextEditorView: View {
    let entry: FileEntry, file: URL
    @State private var text = ""
    @State private var original = ""
    @State private var encoding = String.Encoding.utf8
    @State private var failed = false
    @State private var preview = false
    @State private var closing = false
    @State private var saving = false
    @State private var error: String?
    @AppStorage("ex.text.size") private var size = 15.0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var p
    private var markdown: Bool { ["md", "markdown"].contains(entry.ext) }
    var body: some View {
        NavigationStack {
            Group {
                if failed { ContentUnavailableView("Não foi possível abrir como texto", systemImage: "doc.questionmark", description: Text("O arquivo é grande demais ou não é texto.")) }
                else if preview { ScrollView { Text(rendered).font(.system(size: size)).textSelection(.enabled).frame(maxWidth: 760, alignment: .leading).padding(24).frame(maxWidth: .infinity) } }
                else { TextEditor(text: $text).font(.system(size: size, design: markdown || entry.ext == "txt" ? .default : .monospaced)).scrollContentBackground(.hidden).autocorrectionDisabled(!markdown && entry.ext != "txt").textInputAutocapitalization(markdown || entry.ext == "txt" ? .sentences : .never).padding(.horizontal, 12) }
            }
            .background(p.background.ignoresSafeArea())
            .navigationTitle(entry.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Fechar") { if text != original { closing = true } else { dismiss() } } }
                if markdown { ToolbarItem(placement: .primaryAction) { Button(preview ? "Editar" : "Visualizar", systemImage: preview ? "pencil" : "eye") { preview.toggle() } } }
                if text == original { ToolbarItem(placement: .primaryAction) { Menu("Ferramentas", systemImage: "wand.and.stars") { ContextMenuTools(files: [entry]) { dismiss() } } } }
                ToolbarItem(placement: .primaryAction) { Menu("Tamanho do texto", systemImage: "textformat.size") { Button("Maior", systemImage: "plus") { size = min(30, size + 2) }; Button("Menor", systemImage: "minus") { size = max(9, size - 2) } } }
                ToolbarItem(placement: .confirmationAction) { Button("Salvar") { save(false) }.bold().disabled(text == original || saving).keyboardShortcut("s") }
            }
        }
        .onAppear { if let f = TextFile.read(file) { text = f.text; original = f.text; encoding = f.encoding } else { failed = true } }
        .confirmationDialog("Salvar as alterações?", isPresented: $closing, titleVisibility: .visible) { Button("Salvar") { save(true) }; Button("Descartar", role: .destructive) { dismiss() } }
        .alert("Não foi possível salvar", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK", role: .cancel) {} } message: { Text(error ?? "") }
        .interactiveDismissDisabled()
        .onChange(of: text != original) { Explorer.shared.unsaved = text != original }
    }
    private var rendered: AttributedString { (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text) }
    private func save(_ close: Bool) {
        saving = true; let now = text
        Task {
            do {
                let d = try TempFolder.make(); defer { try? FileManager.default.removeItem(at: d) }
                let u = d.appendingPathComponent(file.lastPathComponent)
                // Caractere novo que a codificação antiga não tem: passa para UTF-8.
                try (now.data(using: encoding) ?? Data(now.utf8)).write(to: u)
                try await Places.shared.source(entry.source).store(u, name: entry.name, in: FolderRef(source: entry.source, path: entry.parent ?? "", name: ""), replacing: entry, progress: { _ in })
                if entry.url == nil { try? Data(contentsOf: u).write(to: file) }
                original = now; Explorer.shared.changed(FolderRef(source: entry.source, path: entry.parent ?? "", name: "")); Busy.shared.say(L("Salvo")); if close { dismiss() }
            } catch { self.error = error.localizedDescription }
            saving = false
        }
    }
}

struct PlayerView: View {
    let entry: FileEntry, file: URL
    @State private var player: AVPlayer?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Group { if let player { AVPlayerBox(player: player).ignoresSafeArea(edges: .bottom) } else { Color.black } }
                .background(.black).navigationTitle(entry.name).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } }
                    ToolbarItem(placement: .primaryAction) { Menu("Ferramentas", systemImage: "wand.and.stars") { ContextMenuTools(files: [entry]) { dismiss() } } }
                    ToolbarItem(placement: .primaryAction) { Button("Adicionar à biblioteca", systemImage: "plus.square.on.square") { dismiss(); Explorer.shared.toMedia([entry]) } }
                }
        }
        .onAppear { try? AVAudioSession.sharedInstance().setCategory(.playback, mode: entry.kind == .video ? .moviePlayback : .default); try? AVAudioSession.sharedInstance().setActive(true); let p = AVPlayer(url: file); player = p; p.play() }
        .onDisappear { player?.pause() }
    }
    private struct AVPlayerBox: UIViewControllerRepresentable {
        let player: AVPlayer
        func makeUIViewController(context: Context) -> AVPlayerViewController { let c = AVPlayerViewController(); c.player = player; c.allowsPictureInPicturePlayback = true; c.canStartPictureInPictureAutomaticallyFromInline = true; return c }
        func updateUIViewController(_: AVPlayerViewController, context: Context) {}
    }
}

/// Visualização do sistema: Office, iWork, imagens e dezenas de outros formatos.
struct LookView: UIViewControllerRepresentable {
    let entry: FileEntry, file: URL, siblings: [FileEntry]
    @Environment(\.dismiss) private var dismiss
    func makeCoordinator() -> Keeper { Keeper(entry, file, siblings) { dismiss() } }
    func makeUIViewController(context: Context) -> UINavigationController {
        let q = QLPreviewController(); q.dataSource = context.coordinator; q.delegate = context.coordinator; q.currentPreviewItemIndex = context.coordinator.start
        q.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { _ in context.coordinator.close() })
        return UINavigationController(rootViewController: q)
    }
    func updateUIViewController(_: UINavigationController, context: Context) {}
    @MainActor final class Keeper: NSObject, @preconcurrency QLPreviewControllerDataSource, @preconcurrency QLPreviewControllerDelegate {
        let items: [(entry: FileEntry, url: URL)], start: Int, close: () -> Void
        init(_ e: FileEntry, _ u: URL, _ s: [FileEntry], _ c: @escaping () -> Void) {
            let i = s.firstIndex(of: e); items = i == nil ? [(e, u)] : s.map { ($0, $0.url ?? u) }; start = i ?? 0; close = c
        }
        func numberOfPreviewItems(in c: QLPreviewController) -> Int { items.count }
        func previewController(_ c: QLPreviewController, previewItemAt i: Int) -> QLPreviewItem { items[i].url as NSURL }
        // Marcações feitas na prévia são salvas em uma cópia ao lado, sem mexer no original.
        func previewController(_ c: QLPreviewController, editingModeFor i: QLPreviewItem) -> QLPreviewItemEditingMode { .createCopy }
        func previewController(_ c: QLPreviewController, didSaveEditedCopyOf i: QLPreviewItem, at u: URL) {
            guard let e = items.first(where: { $0.url == i.previewItemURL })?.entry, let d = try? TempFolder.make() else { return }
            let to = d.appendingPathComponent(FileNames.safe((e.name as NSString).deletingPathExtension + " - " + L("editado") + "." + (u.pathExtension.isEmpty ? e.ext : u.pathExtension)))
            guard (try? FileManager.default.copyItem(at: u, to: to)) != nil else { return }
            Transfers.shared.save([to], to: FolderRef(source: e.source, path: e.parent ?? "", name: ""), title: to.lastPathComponent, cleanup: d)
        }
    }
}
