import SwiftUI

/// Nomes antigos usados por GCPMediaApp.swift; podem sair quando ele chamar AudioStudioView direto.
struct VoiceRecorder: View {
    let library: MediaLibrary
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            AudioStudioView(item: nil, library: library).toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } }
        }.themed().busyOverlay()
    }
}
struct AudioEditor: View {
    let source: URL
    let selectSoundtrack: () -> Void
    let report: (Error) -> Void
    init(source: URL, selectSoundtrack: @escaping () -> Void, report: @escaping (Error) -> Void) { self.source = source; self.selectSoundtrack = selectSoundtrack; self.report = report }
    var body: some View {
        let library = MediaLibrary.shared, item = library.items.first { library.file(for: $0) == source }
        AudioStudioView(item: item, url: item == nil ? source : nil, library: library, tab: .edit)
            .safeAreaInset(edge: .bottom) { Button("Usar como trilha do filme", systemImage: "film", action: selectSoundtrack).buttonStyle(.gcp).padding(6) }
    }
}
