import SwiftUI

/// Arquivos que chegaram de outro app: o que fazer com eles.
struct ArrivedSheet: View {
    let files: [FileEntry]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var p
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(spacing: 16) {
                        if let f = files.first { FileIcon(entry: f, size: 76) }
                        VStack(alignment: .leading, spacing: 4) { Text(files.count == 1 ? files[0].name : L("{0} arquivos", files.count)).font(.title3.bold()).lineLimit(3); Text("Guardado em Recebidos").font(.footnote).foregroundStyle(p.dim) }; Spacer()
                    }
                    HStack(spacing: 10) {
                        if files.count == 1 { Button { go { Explorer.shared.open(files[0]) } } label: { Label("Abrir", systemImage: "arrow.up.forward.app").frame(maxWidth: .infinity) }.buttonStyle(.gcpPrimary) }
                        Button { go { Explorer.shared.sheet = .pickFolder(L("Salvar em")) { Transfers.shared.transfer(files, to: $0, move: true) } } } label: { Label("Salvar em…", systemImage: "folder").frame(maxWidth: .infinity) }.buttonStyle(.gcp)
                    }
                    let l = QuickTool.matching(files)
                    ForEach(QuickTool.Group.allCases) { g in let t = l.filter { $0.group == g }; if !t.isEmpty { VStack(alignment: .leading, spacing: 10) { Text(L(g.rawValue)).font(.headline); LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 10)], spacing: 10) { ForEach(t) { i in ToolTile(tool: i, files: files) { r in go(r) } } } } } }
                }.padding(22)
            }.background(p.background).navigationTitle("Ações rápidas").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } }
        }
    }
    /// Fecha o painel antes, para a próxima tela poder aparecer.
    private func go(_ f: @escaping () -> Void) { dismiss(); Task { try? await Task.sleep(for: .milliseconds(650)); f() } }
}
