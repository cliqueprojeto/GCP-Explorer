import SwiftUI
import UniformTypeIdentifiers

struct ConnectView: View {
    @ObservedObject private var accounts = CloudAccounts.shared
    @State private var preset: WebDAVSource.Preset?
    @State private var setup: CloudKind?
    @State private var linking = false
    @State private var error: String?
    @State private var busy: CloudKind?
    @Environment(\.palette) private var p
    var closes: (() -> Void)?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 6) { Text("Tudo em um só lugar").font(.largeTitle.bold()); Text("Entre com a sua conta. Sem assinatura e sem servidor no meio: o iPad fala direto com o serviço.").foregroundStyle(p.dim) }
                section("Entrar com um toque") {
                    ForEach([CloudKind.google, .onedrive, .dropbox]) { k in
                        card(k.icon, Color(hex: k.tint), k.name, CloudClient.ready(k) ? "Abre a página oficial de login" : "Precisa de um cadastro gratuito, uma única vez", busy == k) { if CloudClient.ready(k) { sign(k) } else { setup = k } }
                    }
                }
                section("Só endereço, usuário e senha") { ForEach(WebDAVSource.Preset.all) { s in card(s.id == "ftp" ? CloudKind.ftp.icon : "server.rack", Color(hex: s.id == "ftp" ? CloudKind.ftp.tint : CloudKind.webdav.tint), s.name, s.id == "ftp" ? "Hospedagem, roteador ou computador" : "WebDAV") { preset = s } } }
                section("Pelo app Arquivos") {
                    card("externaldrive.fill.badge.plus", Color(hex: 0x4c9ffe), "Pasta, pendrive ou iCloud Drive", "Escolha uma vez e ela fica na barra lateral") { linking = true }
                    card("network", Color(hex: 0x34c7a0), "Computador ou NAS da rede (SMB)", "No app Arquivos: ••• › Conectar ao Servidor. Depois vincule a pasta aqui.") { linking = true }
                }
                Text("Senhas e acessos ficam no Keychain deste aparelho.").font(.footnote).foregroundStyle(p.dim)
            }.padding(24)
        }
        .background(p.background).navigationTitle("Conectar").navigationBarTitleDisplayMode(.inline)
        .sheet(item: $preset) { WebDAVForm(preset: $0) { closes?() }.themed() }
        .sheet(item: $setup) { k in NavigationStack { CloudSetupView(kind: k) { setup = nil; Task { try? await Task.sleep(for: .milliseconds(600)); sign(k) } }.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { setup = nil } } } }.themed() }
        .fileImporter(isPresented: $linking, allowedContentTypes: [.folder]) { r in do { let f = try Places.shared.link(r.get()); closes?(); Explorer.shared.show(f) } catch { self.error = error.localizedDescription } }
        .alert("Não foi possível conectar", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK", role: .cancel) {} } message: { Text(error ?? "") }
    }
    private func sign(_ k: CloudKind) {
        guard busy == nil else { return }; busy = k
        Task { do { let a = try await accounts.connect(k); if let s = Places.shared.sources[a.id] { closes?(); Explorer.shared.show(s.root) } } catch is CancellationError {} catch { self.error = error.localizedDescription }; busy = nil }
    }
    private func section<V: View>(_ t: String, @ViewBuilder _ v: () -> V) -> some View { VStack(alignment: .leading, spacing: 12) { Text(L(t)).font(.headline); LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 12)], spacing: 12) { v() } } }
    private func card(_ i: String, _ c: Color, _ t: String, _ h: String, _ wait: Bool = false, _ f: @escaping () -> Void) -> some View {
        Button(action: f) {
            HStack(spacing: 14) {
                Image(systemName: i).font(.title3).foregroundStyle(.white).frame(width: 46, height: 46).background(c.gradient, in: RoundedRectangle(cornerRadius: 13))
                VStack(alignment: .leading, spacing: 3) { Text(L(t)).font(.subheadline.weight(.semibold)); Text(L(h)).font(.caption).foregroundStyle(p.dim).multilineTextAlignment(.leading) }
                Spacer(minLength: 0); if wait { ProgressView() }
            }.padding(14).frame(maxWidth: .infinity, minHeight: 78, alignment: .leading).background(p.surface, in: RoundedRectangle(cornerRadius: 18))
        }.buttonStyle(PressStyle())
    }
}

struct WebDAVForm: View {
    let preset: WebDAVSource.Preset, done: () -> Void
    @State private var server = ""
    @State private var user = ""
    @State private var password = ""
    @State private var name = ""
    @State private var error: String?
    @State private var working = false
    @Environment(\.dismiss) private var dismiss
    private var fixed: Bool { !preset.address.contains("{servidor}") }
    private var url: URL? { WebDAVSource.address(server, preset: preset, user: user) }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if !fixed { TextField("Endereço do servidor", text: $server, prompt: Text(verbatim: "nuvem.exemplo.com")).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled() }
                    TextField("Usuário ou e‑mail", text: $user).textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Senha", text: $password).textContentType(.password)
                    TextField("Nome na barra lateral (opcional)", text: $name)
                } footer: { Text(L(preset.hint)) }
                if ["http", "ftp"].contains(url?.scheme ?? "") { Label("Este endereço não usa criptografia. Use só na sua rede.", systemImage: "lock.open").foregroundStyle(.orange) }
                if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            }.gcpForm().navigationTitle(preset.name).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { if working { ProgressView() } else { Button("Conectar", action: go).bold().disabled(url == nil || user.isEmpty && preset.id != "ftp") } } }
        }.interactiveDismissDisabled(working)
    }
    private func go() {
        guard let url else { return }; working = true; error = nil
        Task { do { let a = try await CloudAccounts.shared.connectWebDAV(name: name.isEmpty && fixed ? preset.name : name, server: url, user: user, password: password, preset: preset.id); dismiss(); done(); if let s = Places.shared.sources[a.id] { Explorer.shared.show(s.root) } } catch { self.error = error.localizedDescription }; working = false }
    }
}

/// Cadastro gratuito do aplicativo no serviço. Feito uma vez, vale para todas as contas.
struct CloudSetupView: View {
    let kind: CloudKind; var ready: () -> Void = {}
    @State private var id = ""
    @State private var picking = false
    @State private var error: String?
    @State private var saved = false
    @Environment(\.palette) private var p
    var body: some View {
        Form {
            Section { Text(L("O {0} só aceita login de aplicativos cadastrados. O cadastro é gratuito, fica na sua conta e serve para todas as suas contas.", kind.name)) }
            Section("Passo a passo") {
                switch kind {
                case .google:
                    step(1, "Se você já usa o GCP-Drive no computador, pule para o passo 5 com o mesmo arquivo.")
                    link(2, "Crie um projeto e ative a Google Drive API.", "https://console.cloud.google.com/apis/library/drive.googleapis.com")
                    link(3, "Em Público-alvo, escolha Externo e toque em Publicar app. Sem isso o login cai a cada 7 dias.", "https://console.cloud.google.com/auth/audience")
                    link(4, "Em Clientes, crie um do tipo App para computador e baixe o JSON.", "https://console.cloud.google.com/auth/clients")
                    step(5, "Escolha aqui o arquivo client_secret….json.")
                case .onedrive:
                    link(1, "No Microsoft Entra, crie um registro para contas de qualquer diretório e contas pessoais.", "https://entra.microsoft.com/#view/Microsoft_AAD_RegisteredApps/CreateApplicationBlade")
                    step(2, "Em URI de redirecionamento, escolha Cliente público/nativo e informe http://localhost")
                    step(3, "Copie o ID do aplicativo (cliente) e cole abaixo.")
                default:
                    link(1, "Crie um app com Scoped access e Full Dropbox.", "https://www.dropbox.com/developers/apps/create")
                    step(2, "Em Permissions, marque account_info.read, files.metadata.read, files.metadata.write, files.content.read e files.content.write.")
                    step(3, "Em Settings, copie a App key e cole abaixo. Em Redirect URIs, adicione db-SUA_APP_KEY://oauth2")
                }
            }
            Section {
                if kind == .google { Button("Escolher o arquivo JSON", systemImage: "doc.badge.plus") { picking = true }.bold() }
                else { TextField(kind == .dropbox ? "App key" : "ID do aplicativo", text: $id).textInputAutocapitalization(.never).autocorrectionDisabled(); Button("Guardar") { attempt { try CloudClient.set(kind, id: id) } }.bold().disabled(id.trimmingCharacters(in: .whitespaces).count < 8) }
                if CloudClient.custom(kind) { Button("Remover cadastro", role: .destructive) { try? CloudClient.set(kind, id: ""); saved = false; id = "" } }
            } footer: { if let error { Text(error).foregroundStyle(.red) } else if saved || CloudClient.ready(kind) { Label("Cadastro pronto", systemImage: "checkmark.circle.fill").foregroundStyle(.green) } }
        }.gcpForm().navigationTitle(kind.name).navigationBarTitleDisplayMode(.inline)
            .fileImporter(isPresented: $picking, allowedContentTypes: [.json]) { r in attempt { let u = try r.get(), ok = u.startAccessingSecurityScopedResource(); defer { if ok { u.stopAccessingSecurityScopedResource() } }; try CloudClient.importGoogle(u) } }
    }
    private func attempt(_ f: () throws -> Void) { do { try f(); error = nil; saved = true; ready() } catch { self.error = error.localizedDescription } }
    private func step(_ n: Int, _ t: String) -> some View { Label { Text(L(t)) } icon: { Image(systemName: "\(n).circle.fill").foregroundStyle(p.accent) } }
    private func link(_ n: Int, _ t: String, _ u: String) -> some View { VStack(alignment: .leading, spacing: 6) { step(n, t); if let u = URL(string: u) { Link("Abrir página", destination: u).font(.footnote.weight(.semibold)).padding(.leading, 36) } } }
}

struct AccountsView: View {
    @ObservedObject private var accounts = CloudAccounts.shared
    @ObservedObject private var places = Places.shared
    @State private var removing: CloudAccount?
    @State private var renaming: CloudAccount?
    @State private var name = ""
    var body: some View {
        Form {
            Section("Contas") {
                ForEach(accounts.list) { a in
                    HStack { Label { VStack(alignment: .leading) { Text(a.title); Text(a.kind.name).font(.caption).foregroundStyle(.secondary) } } icon: { Image(systemName: a.kind.icon).foregroundStyle(Color(hex: a.kind.tint)) }; Spacer()
                        Menu("Opções", systemImage: "ellipsis.circle") { Button("Renomear", systemImage: "pencil") { name = a.title; renaming = a }; Button("Desconectar", systemImage: "xmark", role: .destructive) { removing = a } }.labelStyle(.iconOnly) }
                }
                if accounts.list.isEmpty { Text("Nenhuma conta conectada.").foregroundStyle(.secondary) }
                Button("Conectar", systemImage: "plus") { Explorer.shared.section = .accounts }
            }
            Section("Pastas vinculadas") {
                ForEach(places.linked) { f in HStack { Label(f.name, systemImage: places.reachable(f) ? "externaldrive.fill" : "externaldrive.badge.xmark"); Spacer(); Button("Desvincular") { places.unlink(f) }.font(.footnote) } }
                if places.linked.isEmpty { Text("Nenhuma pasta vinculada.").foregroundStyle(.secondary) }
            }
            Section("Cadastros de nuvem") { ForEach([CloudKind.google, .onedrive, .dropbox]) { k in NavigationLink(value: AppPage.cloud(k))  { LabeledContent(k.name) { Text(CloudClient.ready(k) ? "Pronto" : "Falta configurar") } } } }
        }.gcpForm().navigationTitle("Contas e pastas").navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Desconectar esta conta? Os arquivos continuam no serviço.", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { a in Button("Desconectar", role: .destructive) { accounts.remove(a) } }
            .alert("Renomear", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { a in TextField("Nome", text: $name); Button("Salvar") { if !name.isEmpty { accounts.rename(a, name) } }; Button("Cancelar", role: .cancel) {} }
    }
}
