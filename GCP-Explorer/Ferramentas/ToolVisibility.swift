import SwiftUI

/// Ferramentas que o usuário escondeu. Sem escolha, todas aparecem.
@MainActor
final class HiddenTools: ObservableObject {
    static let shared = HiddenTools()
    @Published var ids: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "ex.tools.hidden") ?? []) { didSet { UserDefaults.standard.set(ids.sorted(), forKey: "ex.tools.hidden") } }
    func shows(_ id: String) -> Bool { !ids.contains(id) }
    func set(_ l: [String], _ on: Bool) { if on { ids.subtract(l) } else { ids.formUnion(l) } }
}
struct ToolVisibilityPage: View {
    @ObservedObject private var hidden = HiddenTools.shared
    @State private var query = ""
    @Environment(\.palette) private var p
    var body: some View {
        List {
            Section { LabeledContent("Visíveis", value: L("{0} de {1}", QuickTool.list.count - hidden.ids.count, QuickTool.list.count)); Button("Mostrar todas") { withAnimation { hidden.ids = [] } }.disabled(hidden.ids.isEmpty) } footer: { Text("O que você ocultar some do Início, das Ferramentas, das Ferramentas de PDF e dos menus dos arquivos. Nada é apagado.") }
            ForEach(QuickTool.Group.allCases) { g in
                let all = QuickTool.list.filter { $0.group == g }, l = all.filter { query.isEmpty || L($0.title).localizedStandardContains(query) }
                if !l.isEmpty {
                    Section {
                        ForEach(l) { t in Toggle(isOn: Binding(get: { hidden.shows(t.id) }, set: { hidden.set([t.id], $0) })) { HStack(spacing: 12) { Image(systemName: t.icon).font(.footnote.weight(.bold)).foregroundStyle(.white).frame(width: 32, height: 32).background(Color(hex: t.color).gradient, in: RoundedRectangle(cornerRadius: 9)); Text(L(t.title)) } } }
                    } header: { HStack { Text(L(g.rawValue)); Spacer(); let on = all.contains { !hidden.shows($0.id) }; Button(on ? "Mostrar grupo" : "Ocultar grupo") { withAnimation { hidden.set(all.map(\.id), on) } }.font(.caption).textCase(nil) } }
                }
            }
        }.gcpForm().searchable(text: $query, prompt: "Buscar ferramenta").navigationTitle("Ferramentas visíveis").navigationBarTitleDisplayMode(.inline)
    }
}
