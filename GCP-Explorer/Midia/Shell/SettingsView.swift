import CoreImage.CIFilterBuiltins
import SwiftUI

struct SettingsView: View {
    @ObservedObject var library: MediaLibrary
    @Environment(\.dismiss) private var dismiss
    @AppStorage("appearance") private var appearance = "auto"
    @AppStorage("theme") private var theme = "prisma"
    @AppStorage("lang") private var lang = "auto"
    @Environment(\.palette) private var p
    var body: some View {
        NavigationStack {
            Form {
                Section("Aparência") {
                    Picker("Modo", selection: $appearance) { Text("Sistema").tag("auto"); Text("Claro").tag("light"); Text("Escuro").tag("dark") }.pickerStyle(.segmented)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 10)], spacing: 10) {
                        ForEach(AppTheme.all) { t in
                            Button { theme = t.id } label: {
                                VStack(spacing: 5) {
                                    HStack(spacing: 0) { t.dark.background; t.dark.surface; t.dark.accent; t.light.accent; t.light.background }.frame(height: 34).clipShape(RoundedRectangle(cornerRadius: 7))
                                    Text(L(t.name)).font(.caption)
                                }.padding(6).overlay(RoundedRectangle(cornerRadius: 10).stroke(theme == t.id ? p.accent : p.text.opacity(0.12), lineWidth: theme == t.id ? 2 : 1))
                            }.buttonStyle(.plain).accessibilityAddTraits(theme == t.id ? .isSelected : [])
                        }
                    }
                }
                Section("Idioma") { Picker("Idioma", selection: Binding(get: { lang }, set: { AppLanguage.chosen = $0; lang = $0 })) { ForEach(AppLanguage.options, id: \.id) { Text(L($0.name)).tag($0.id) } } }
                Section("Sistema") { NavigationLink("Permissões e app padrão") { PermissionsView() } }
                Section("Salvar em") { SaveFoldersPanel() }
                Section("IA e modelos") { NavigationLink("Chaves e modelos de IA") { AISetupView() } }
                Section("Ajuda") {
                    NavigationLink("Atalhos de teclado") { ShortcutsView() }
                    NavigationLink("Instalar e renovar no SideStore") { SideStoreGuide() }
                    Link("Novidades e versões", destination: URL(string: "https://github.com/cliqueprojeto/GCP-Explorer/releases")!)
                    NavigationLink("Apoie o projeto") { SupportView() }
                    NavigationLink("Sobre e licenças") { AboutView() }
                }
            }
            .gcpForm().onDisappear { AIAudio.install() }.navigationTitle("Configurações").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Concluir") { dismiss() } } }
        }
    }
}

struct AISetupView: View {
    @AppStorage("ai.provider") private var provider = ""
    @AppStorage("ai.model") private var model = ""
    @State private var editing: AIProvider?
    @State private var refresh = 0
    @State private var checking = false
    @State private var results: [(String, String, Bool)] = []
    private func check() {
        checking = true; results = []
        Task {
            for p in AIProvider.all where p.configured && !p.special {
                do { let l = AIClient.rank(p.id, try await AIClient.models(p.id)); results.append((p.name, l.isEmpty ? L("Nenhum modelo compatível nesta conta.") : L("Chave válida · {0} modelos · indicado: {1}", l.count, l[0]), !l.isEmpty)) } catch { results.append((p.name, error.localizedDescription, false)) }
            }
            checking = false
        }
    }
    var body: some View {
        Form {
            Section { Text("A IA é opcional: o app inteiro funciona sem ela. Suas chaves ficam no Keychain deste aparelho. Ao usar o Assistente, o pedido e a foto escolhida vão para o provedor configurado.").font(.footnote) }
            if !model.isEmpty { Section("Em uso") { LabeledContent(AIProvider.find(provider)?.name ?? provider, value: model) } }
            Section("Provedores") {
                ForEach(AIProvider.all) { p in
                    Button { editing = p } label: {
                        HStack { VStack(alignment: .leading) { Text(p.name); if !p.free.isEmpty { Text(L(p.free)).font(.caption).foregroundStyle(.secondary) } }; Spacer(); Image(systemName: p.configured ? "checkmark.circle.fill" : "plus.circle") }
                    }
                }
            }.id(refresh)
            Section { Button(checking ? "Testando…" : "Testar todas as chaves", systemImage: "checkmark.shield") { check() }.disabled(checking || !AIProvider.all.contains { $0.configured && !$0.special }); ForEach(results, id: \.0) { r in Label { VStack(alignment: .leading) { Text(r.0); Text(r.1).font(.caption).foregroundStyle(.secondary) } } icon: { Image(systemName: r.2 ? "checkmark.circle.fill" : "xmark.octagon.fill").foregroundStyle(r.2 ? .green : .red) } } } footer: { Text("Para começar sem gastar: Google Gemini lê documentos longos e imagens; Groq é o mais rápido. Para usar sem internet: Ollama no seu computador.") }
        }
        .gcpForm().navigationTitle("IA e modelos")
        .sheet(item: $editing, onDismiss: { refresh += 1 }) { AIKeyEditor(p: $0).themed() }
    }
}
private struct AIKeyEditor: View {
    let p: AIProvider
    @State private var key = ""
    @State private var status = ""
    @State private var models: [String] = []
    @State private var testing = false
    @AppStorage("ai.provider") private var provider = ""
    @AppStorage("ai.model") private var model = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                if p.id == "ollama" {
                    TextField("Endereço (ex.: 192.168.0.10:11434)", text: $key).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Text("O computador precisa estar na mesma rede, com o Ollama aberto para a rede (OLLAMA_HOST=0.0.0.0).").font(.footnote)
                } else { SecureField(p.configured ? "Chave guardada (digite para trocar)" : "Chave", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled() }
                if let u = URL(string: p.keyURL) { Link("Conseguir uma chave", destination: u) }
                Button(testing ? "Testando…" : "Salvar e testar") { test() }.disabled(testing || (key.isEmpty && !p.configured))
                if !status.isEmpty { Text(status).font(.footnote) }
                if !models.isEmpty {
                    Section { ForEach(picks, id: \.id) { m in Button { provider = p.id; model = m.id } label: { HStack { VStack(alignment: .leading, spacing: 3) { Text(m.id).foregroundStyle(.primary); Text(L(m.why)).font(.caption).foregroundStyle(.secondary) }; Spacer(); Text(L(m.cost)).font(.caption2.bold()).padding(.horizontal, 8).padding(.vertical, 4).background((m.cost == "Pago" ? Color.orange : .green).opacity(0.18), in: Capsule()); Image(systemName: provider == p.id && model == m.id ? "checkmark.circle.fill" : "circle") } } } } header: { Text("Recomendados para você") } footer: { Text("Escolhidos entre os modelos que a sua conta oferece hoje. Limites e preços são definidos pelo provedor.") }
                }
                if !models.isEmpty { Section("Modelo do Assistente") { Picker("Modelo", selection: Binding(get: { provider == p.id ? model : "" }, set: { provider = p.id; model = $0 })) { Text("—").tag(""); ForEach(models, id: \.self) { Text($0).tag($0) } }.pickerStyle(.navigationLink) } }
                if p.configured { Button("Apagar chave", role: .destructive) { try? Keychain.set(p.id, nil); if provider == p.id { provider = ""; model = "" }; dismiss() } }
            }.gcpForm().navigationTitle(p.name).navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .confirmationAction) { Button("Concluir") { dismiss() } } }
        }
    }
    private struct Pick { let id: String, why: String, cost: String }
    /// Um modelo de cada perfil, do mais novo para o mais antigo.
    private var picks: [Pick] {
        var out: [Pick] = []
        let paid = p.free.isEmpty || p.id == "openrouter"
        func add(_ m: String?, _ why: String) { if let m, !out.contains(where: { $0.id == m }) { out.append(Pick(id: m, why: why, cost: m.hasSuffix(":free") ? "Grátis" : paid ? "Pago" : p.id == "ollama" ? "Grátis" : "Grátis com limite")) } }
        if p.id == "openrouter" { add(models.first { $0.hasSuffix(":free") }, "Melhor opção gratuita") }
        add(models.first { AIClient.tier($0) >= 3 }, "Mais capaz: documentos longos e difíceis"); add(models.first { AIClient.tier($0) == 2 || AIClient.tier($0) == 1.5 }, "Equilíbrio entre qualidade e custo"); add(models.first { AIClient.tier($0) <= 1 }, "Mais rápido e econômico")
        return out
    }
    private func test() {
        testing = true; status = ""
        Task {
            defer { testing = false }
            do {
                if !key.isEmpty { try Keychain.set(p.id, key.trimmingCharacters(in: .whitespacesAndNewlines)); key = p.id == "ollama" ? key : "" }
                if p.special { status = L("Chave guardada."); return }
                models = AIClient.rank(p.id, try await AIClient.models(p.id))
                guard !models.isEmpty else { status = L("Nenhum modelo compatível nesta conta."); return }
                var last = ""
                for m in models.prefix(4) {
                    do {
                        _ = try await AIClient.chat(provider: p.id, model: m, system: "", messages: [AIMessage(role: .user, text: "Reply with OK.")], maxTokens: 64)
                        provider = p.id; model = m; status = L("Funcionando com {0}.", m); return
                    } catch { last = error.localizedDescription }
                }
                status = last
            } catch { status = error.localizedDescription }
        }
    }
}

struct ShortcutsView: View {
    private let rows: [(String, String)] = [("⌘O", "Abrir arquivos"), ("⇧⌘O", "Importar pasta"), ("⌘J", "Assistente"), ("⌘1 – ⌘4", "Galeria, Músicas, Filmes, Ferramentas"), ("⌘,", "Configurações"), ("← →", "Imagem anterior / próxima"), ("Espaço", "Apresentação no visualizador; tocar ou pausar nos editores"), ("0 – 5", "Estrelas"), ("P · X · U", "Escolhida · rejeitada · sem bandeira"), ("E · G", "Editar · voltar à galeria"), ("⌘Z · ⇧⌘Z", "Desfazer · refazer"), ("S", "Dividir na agulha (filmes e áudio)"), ("⌘D", "Duplicar clipe"), ("Delete", "Excluir trecho")]
    var body: some View { List(rows, id: \.0) { LabeledContent(L($0.1), value: $0.0) }.gcpForm().navigationTitle("Atalhos de teclado") }
}
struct SideStoreGuide: View {
    var body: some View {
        List {
            Label("Baixe o IPA novo e guarde no app Arquivos.", systemImage: "1.circle")
            Label("Conecte ao Wi‑Fi e ligue o túnel do SideStore (LocalDevVPN ou WireGuard).", systemImage: "2.circle")
            Label("No SideStore, abra My Apps, toque em + e escolha o IPA. Instale por cima: a biblioteca é mantida.", systemImage: "3.circle")
            Label("Toque em Refresh All ao menos uma vez por semana. A assinatura gratuita vale 7 dias.", systemImage: "4.circle")
            Section { Text("A conta gratuita aceita até 3 apps instalados por este método, contando o SideStore. Não apague o app para atualizar: apagar remove a biblioteca.").font(.footnote) }
        }.gcpForm().navigationTitle("SideStore")
    }
}
struct SupportView: View {
    static let pix = "00020126850014br.gov.bcb.pix0136e474b71b-7491-4eac-992f-632652e5a4eb0223DEV GESTAO CULTURAL PRO5204000053039865802BR5915BRUNO ALBERTINI6006BRASIL62200516ChromeExtensions63042B27"
    private var qr: UIImage? {
        let f = CIFilter.qrCodeGenerator(); f.message = Data(Self.pix.utf8)
        guard let o = f.outputImage?.transformed(by: .init(scaleX: 8, y: 8)), let c = CIContext().createCGImage(o, from: o.extent) else { return nil }
        return UIImage(cgImage: c)
    }
    var body: some View {
        List {
            Text("O GCP Explorer é livre e gratuito. Todas as funções estão disponíveis sem contribuição.")
            Section("PIX · Brasil") {
                if let qr { Image(uiImage: qr).interpolation(.none).resizable().scaledToFit().frame(maxWidth: 220).padding(10).background(.white).frame(maxWidth: .infinity).accessibilityLabel("QR Code PIX") }
                Button("Copiar código PIX", systemImage: "doc.on.doc") { UIPasteboard.general.string = Self.pix; Busy.shared.say(L("Copiado")) }
            }
            Section("Internacional") { Link("Contribuir via Stripe", destination: URL(string: "https://donate.stripe.com/fZu4gzeBSfhbd7451F6Ri00")!) }
        }.gcpForm().navigationTitle("Apoie o projeto")
    }
}
struct AboutView: View {
    var body: some View {
        List {
            LabeledContent("Versão", value: "\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""))")
            Text("Desenvolvido por Bruno Albertini | Gestão Cultural Pro")
            Link("gestaoculturalpro.com.br", destination: URL(string: "https://www.gestaoculturalpro.com.br")!)
            Link("Código-fonte do módulo de mídia (GPL-3.0)", destination: URL(string: "https://github.com/cliqueprojeto/GCP-Fluid-Midia")!)
            Section("Licenças") {
                Text("Módulo de mídia (GCP-Fluid Mídia): GNU General Public License v3.0 ou posterior.")
                Text("Perfis de lentes: banco de dados lensfun, CC BY-SA 3.0.")
                Text(verbatim: L("Separação de voz e stems: modelo HTDemucs, licença MIT.") + " Copyright (c) Meta Platforms, Inc. and affiliates.")
                NavigationLink("Licença do HTDemucs") { ScrollView { Text(verbatim: (Bundle.main.url(forResource: "Demucs-LICENSE", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) }) ?? "").font(.footnote).textSelection(.enabled).padding().readable() } }
            }
        }.gcpForm().navigationTitle("Sobre")
    }
}
