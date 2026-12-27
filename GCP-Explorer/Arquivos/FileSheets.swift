import SwiftUI

/// Renomear um item ou vários de uma vez, com prévia.
struct RenameSheet: View {
    let items: [FileEntry]
    @State private var name = ""
    @State private var mode = 0
    @State private var find = ""
    @State private var with = ""
    @State private var start = 1
    @State private var error: String?
    @State private var working = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var p
    @FocusState private var focus: Bool
    var body: some View {
        NavigationStack {
            Form {
                if items.count == 1 { TextField("Nome", text: $name).focused($focus).autocorrectionDisabled().onSubmit(run) }
                else {
                    Section { Picker("Modo", selection: $mode) { Text("Substituir").tag(0); Text("Numerar").tag(1); Text("Prefixo").tag(2) }.pickerStyle(.segmented)
                        if mode == 0 { TextField("Localizar", text: $find); TextField("Substituir por", text: $with) } else { TextField(mode == 1 ? "Nome base" : "Texto antes do nome", text: $name); if mode == 1 { Stepper(L("Começar em {0}", start), value: $start, in: 0...9999) } } }
                    Section("Prévia") { ForEach(Array(items.prefix(8).enumerated()), id: \.element.id) { n, e in VStack(alignment: .leading) { Text(e.name).font(.caption).foregroundStyle(p.dim).strikethrough(result(e, n) != e.name); Text(result(e, n)) } } }
                }
                if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            }.gcpForm().navigationTitle("Renomear").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button("Renomear", action: run).disabled(working) } }
        }.onAppear { if items.count == 1 { name = items[0].name; focus = true } }.interactiveDismissDisabled(working)
    }
    private func result(_ e: FileEntry, _ n: Int) -> String {
        if items.count == 1 { return name }
        let ext = e.isFolder ? "" : (e.name as NSString).pathExtension, base = ext.isEmpty ? e.name : (e.name as NSString).deletingPathExtension, tail = ext.isEmpty ? "" : "." + ext
        switch mode {
        case 0: return find.isEmpty ? e.name : base.replacingOccurrences(of: find, with: with, options: .caseInsensitive) + tail
        case 1: return (name.isEmpty ? base : name) + " " + String(format: "%0\(String(start + items.count).count)d", start + n) + tail
        default: return name + e.name
        }
    }
    private func run() {
        working = true; error = nil
        Task {
            var bad: [String] = []
            for (n, e) in items.enumerated() { do { try await Explorer.shared.rename(e, result(e, n)) } catch { bad.append("\(e.name): \(error.localizedDescription)") } }
            working = false
            if bad.isEmpty { Explorer.shared.active.selecting = false; dismiss() } else { error = bad.prefix(4).joined(separator: "\n") }
        }
    }
}

struct FileInfoSheet: View {
    let entry: FileEntry
    @State private var size: Int64?
    @State private var count: Int?
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var places = Places.shared
    var body: some View {
        NavigationStack {
            List {
                HStack { Spacer(); FileIcon(entry: entry, size: 130); Spacer() }.listRowBackground(Color.clear)
                LabeledContent("Nome", value: entry.name)
                LabeledContent("Tipo", value: entry.isFolder ? L("Pasta") : entry.ext.uppercased())
                if let s = size ?? (entry.isFolder ? nil : entry.size) { LabeledContent("Tamanho", value: s.formatted(.byteCount(style: .file))) }
                if let count { LabeledContent("Itens", value: "\(count)") }
                if let d = entry.modified { LabeledContent("Modificado", value: d.formatted(.dateTime.day().month().year().hour().minute().locale(AppLanguage.locale))) }
                LabeledContent("Local", value: places.title(entry.source))
                if let t = places.tags[entry.id] { LabeledContent("Etiqueta") { Label(L(t.name), systemImage: "circle.fill").foregroundStyle(t.color) } }
            }.gcpForm().navigationTitle("Informações").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .confirmationAction) { Button("Concluir") { dismiss() } } }
        }
        .task {
            guard entry.isFolder, let u = entry.url else { return }
            let r = await Task.detached { (FolderSize.of(u), (try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: .skipsHiddenFiles).count) ?? 0) }.value; size = r.0; count = r.1
        }
    }
}

struct FolderPickerSheet: View {
    let title: String, done: (FolderRef) -> Void
    @StateObject private var pane = Pane(Explorer.shared.active.folder)
    @State private var root = false
    @State private var naming = false
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var p
    @ObservedObject private var places = Places.shared
    private var blocked: Bool { places.sources[pane.folder.source] is GoogleDriveSource && ["", "@shared", "@drives"].contains(pane.folder.path) }
    var body: some View {
        NavigationStack {
            List {
                if root { ForEach(places.sources.values.map(\.root).sorted { $0.source == Places.appID ? true : $1.source == Places.appID ? false : $0.name < $1.name }) { f in Button { root = false; pane.reset(f) } label: { Label(places.title(f.source), systemImage: places.icon(f.source)) } } }
                else {
                    Button { if pane.canUp { pane.up() } else { root = true } } label: { Label("Voltar", systemImage: "arrow.up.left") }
                    if pane.loading, pane.entries.isEmpty { ProgressView() }
                    if let e = pane.error { Text(e).foregroundStyle(.orange) }
                    ForEach(pane.shown.filter(\.isFolder)) { e in Button { pane.open(e.folder) } label: { Label { Text(e.name).foregroundStyle(p.text) } icon: { Image(systemName: "folder.fill").foregroundStyle(FileKind.folder.color) } } }
                }
            }.gcpForm().navigationTitle(root ? L("Locais") : pane.folder.path.isEmpty ? places.title(pane.folder.source) : pane.folder.name).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button(L(title)) { let f = pane.folder; dismiss(); done(f) }.disabled(root || blocked || pane.error != nil) }
                    ToolbarItem(placement: .bottomBar) { Button("Nova pasta", systemImage: "folder.badge.plus") { name = ""; naming = true }.disabled(root || blocked) }
                }
                .alert("Nova pasta", isPresented: $naming) { TextField("Nome", text: $name); Button("Criar") { Task { do { let f = try await places.source(pane.folder.source).makeFolder(FileNames.valid(name), in: pane.folder); Explorer.shared.changed(pane.folder); pane.open(f) } catch { Busy.shared.say(error.localizedDescription) } } }; Button("Cancelar", role: .cancel) {} }
        }.busyOverlay().task { pane.reload() }
    }
}

struct FileTrashView: View {
    @State private var items: [FileTrash.Item] = []
    @State private var asking = false
    @State private var one: FileTrash.Item?
    @Environment(\.palette) private var p
    var body: some View {
        List {
            if !items.isEmpty { Section { ForEach(items) { i in
                HStack(spacing: 12) {
                    Image(systemName: FileKind.of((i.name as NSString).pathExtension.lowercased()).icon).foregroundStyle(p.dim).frame(width: 30)
                    VStack(alignment: .leading) { Text(i.name).lineLimit(1); Text(i.date.formatted(.relative(presentation: .named).locale(AppLanguage.locale))).font(.caption).foregroundStyle(p.dim) }
                    Spacer(); Button("Restaurar") { attempt { try FileTrash.shared.restore(i, base: Places.shared.app.base) } }.buttonStyle(.gcp)
                    Button("Excluir", systemImage: "trash", role: .destructive) { one = i }.labelStyle(.iconOnly).buttonStyle(.borderless)
                }.listRowBackground(p.surface)
            } } footer: { Text("Os itens são apagados depois de 30 dias. Exclusões em pastas vinculadas e nuvens não passam por aqui.") } }
        }.gcpForm().overlay { if items.isEmpty { ContentUnavailableView("Lixeira vazia", systemImage: "trash") } }
            .navigationTitle("Lixeira").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .primaryAction) { Button("Esvaziar") { asking = true }.disabled(items.isEmpty) } }
            .confirmationDialog("Apagar tudo da Lixeira? Não dá para desfazer.", isPresented: $asking, titleVisibility: .visible) { Button("Apagar tudo", role: .destructive) { attempt { try FileTrash.shared.erase(items) } } }
            .confirmationDialog("Apagar este item de vez? Não dá para desfazer.", isPresented: Binding(get: { one != nil }, set: { if !$0 { one = nil } }), titleVisibility: .visible, presenting: one) { i in Button("Apagar", role: .destructive) { attempt { try FileTrash.shared.erase([i]) } } }
            .onAppear { items = FileTrash.shared.items() }
    }
    private func attempt(_ f: () throws -> Void) { do { try f() } catch { MediaLibrary.shared.error = error.localizedDescription }; items = FileTrash.shared.items(); Explorer.shared.refresh() }
}

struct TaggedView: View {
    let tag: Places.Tag
    @ObservedObject private var places = Places.shared
    var body: some View {
        MarkList(marks: places.tagged.filter { places.tags[$0.id] == tag }).overlay { if !places.tags.values.contains(tag) { ContentUnavailableView("Nenhum item com esta etiqueta", systemImage: "tag", description: Text("Toque e segure um arquivo e escolha Etiqueta.")) } }
            .navigationTitle(L(tag.name)).navigationBarTitleDisplayMode(.inline)
    }
}
struct MarkList: View {
    let marks: [Places.Mark]
    @Environment(\.palette) private var p
    var body: some View {
        List(marks) { m in
            Button { MarkList.open(m) } label: {
                HStack(spacing: 12) { FileIcon(entry: Places.shared.entry(m) ?? FileEntry(source: m.source, path: m.path, name: m.name, isFolder: m.folder), size: 40); VStack(alignment: .leading) { Text(m.name).foregroundStyle(p.text).lineLimit(1); Text(Places.shared.title(m.source)).font(.caption).foregroundStyle(p.dim) }; Spacer() }
            }.listRowBackground(p.surface)
        }.gcpForm()
    }
    @MainActor static func open(_ m: Places.Mark) {
        guard let e = Places.shared.entry(m) else { Busy.shared.say(L("“{0}” não está disponível. Confira a conexão ou vincule de novo.", m.name)); return }
        if m.folder { Explorer.shared.show(m.ref) } else { Explorer.shared.open(e) }
    }
}
struct TransfersView: View {
    @ObservedObject private var t = Transfers.shared
    @Environment(\.palette) private var p
    var body: some View {
        List { ForEach(t.jobs) { Row(j: $0).listRowBackground(p.surface) } }.gcpForm().overlay { if t.jobs.isEmpty { ContentUnavailableView("Nenhuma transferência", systemImage: "arrow.left.arrow.right", description: Text("Cópias, envios e conversões aparecem aqui.")) } }
            .navigationTitle("Transferências").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .primaryAction) { Button("Limpar concluídas") { t.clear() }.disabled(t.jobs.allSatisfy(\.active)) } }
    }
    private struct Row: View {
        @ObservedObject var j: Transfers.Job
        @Environment(\.palette) private var p
        var body: some View {
            HStack(spacing: 14) {
                Image(systemName: j.icon).font(.title3).foregroundStyle(p.accent).frame(width: 34)
                VStack(alignment: .leading, spacing: 4) {
                    Text(j.title).lineLimit(1)
                    switch j.state {
                    case .running: ProgressView(value: min(1, j.progress)); if !j.detail.isEmpty { Text(j.detail).font(.caption).foregroundStyle(p.dim).lineLimit(1) }
                    case .waiting: Text("Na fila").font(.caption).foregroundStyle(p.dim)
                    case .done: Text("Concluída").font(.caption).foregroundStyle(.green)
                    case .cancelled: Text("Cancelada").font(.caption).foregroundStyle(p.dim)
                    case .failed(let m): Text(m).font(.caption).foregroundStyle(.red)
                    }
                }
                Spacer(); if j.active { Button("Cancelar", systemImage: "xmark.circle.fill") { j.cancel() }.labelStyle(.iconOnly).foregroundStyle(p.dim) }
            }.padding(.vertical, 4)
        }
    }
}
