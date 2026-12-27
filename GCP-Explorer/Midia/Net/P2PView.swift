import SwiftUI

struct P2PView: View {
    enum Mode: Hashable { case tracks, albums, folders }
    @ObservedObject var library: MediaLibrary
    let open: (MediaItem) -> Void
    @ObservedObject private var net = P2PStore.shared
    @Environment(\.palette) private var palette
    @State private var user = ""
    @State private var password = ""
    @State private var showAccount = false
    @State private var showPassword = false
    @State private var connecting = false
    @State private var query = ""
    @State private var video = false
    @State private var mode = Mode.tracks
    @State private var expanded: Set<String> = []
    @State private var explore = ""

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                account
                if let n = net.notice {
                    HStack { Label(n, systemImage: "info.circle").font(.subheadline); Spacer(); NetIconButton("Fechar", "xmark") { net.notice = nil } }
                        .padding(.leading, 12).background(palette.surface, in: RoundedRectangle(cornerRadius: 10))
                }
                search
                if !net.transfers.isEmpty { transfers }
                results
            }.padding()
        }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: net.notice) { _, n in if let n { UIAccessibility.post(notification: .announcement, argument: n) } }
        .task {
            // Posição na fila dos outros usuários, enquanto a tela está aberta.
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(60)); if !Task.isCancelled { net.refreshPlaces() } }
        }
    }
    private func card<V: View>(@ViewBuilder _ content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content).frame(maxWidth: .infinity, alignment: .leading)
            .padding(14).background(palette.panel, in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: Conta

    private var account: some View {
        card {
            HStack {
                Image(systemName: "globe").foregroundStyle(palette.accent)
                VStack(alignment: .leading) {
                    Text("Busca e download entre usuários").font(.headline)
                    Text(net.state == .online ? L("Conectado") + " · " + net.user : connecting || net.state == .connecting ? L("Conectando…") : L("Desconectado")).font(.caption).foregroundStyle(palette.dim)
                }
                Spacer()
                if net.state == .online { Button("Desconectar") { net.logout() }.buttonStyle(.gcp) }
                else if connecting { ProgressView() }
                else if net.savedUser != nil { Button("Conectar") { connect { await net.connectSaved() } }.buttonStyle(.gcpPrimary) }
                NetIconButton("Conta", "person.crop.circle") { showAccount.toggle() }
            }
            Text("Baixe apenas conteúdos que você tem o direito de usar. Os arquivos vêm de outros usuários: confira a qualidade antes de guardar.").font(.footnote).foregroundStyle(palette.dim)
            if net.savedUser == nil || showAccount {
                Text("Use um nome e uma senha só para esta rede: se o nome estiver livre, a conta é criada no primeiro acesso. A senha fica no Keychain deste aparelho; a rede não criptografa a conexão, então não repita uma senha de outro serviço.").font(.footnote).foregroundStyle(palette.dim)
                TextField("Nome de usuário", text: $user).textFieldStyle(.roundedBorder).textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.username)
                HStack {
                    Group { if showPassword { TextField("Senha", text: $password) } else { SecureField("Senha", text: $password) } }
                        .textFieldStyle(.roundedBorder).textInputAutocapitalization(.never).autocorrectionDisabled()
                    NetIconButton(showPassword ? "Ocultar senha" : "Mostrar senha", showPassword ? "eye.slash" : "eye") { showPassword.toggle() }
                }
                HStack {
                    Button("Entrar com esta conta") { connect { let ok = await net.login(user: user, password: password); if ok { password = ""; showAccount = false }; return ok } }
                        .buttonStyle(.gcpPrimary).disabled(user.isEmpty || password.isEmpty || connecting)
                    Button("Gerar nome e senha") { let s = P2PAccount.suggestion(); user = s.user; password = s.password; showPassword = true }.buttonStyle(.gcp)
                    if net.savedUser != nil { Button("Esquecer conta", role: .destructive) { net.forget() }.buttonStyle(.gcp) }
                }
            }
        }
        .onAppear { if user.isEmpty { user = net.savedUser ?? "" } }
    }
    private func connect(_ work: @escaping () async -> Bool) {
        connecting = true
        Task { _ = await work(); connecting = false }
    }

    // MARK: Busca

    private var search: some View {
        card {
            Picker("Tipo", selection: $video) { Text("Áudio").tag(false); Text("Vídeo").tag(true) }.pickerStyle(.segmented)
            HStack {
                TextField(video ? "Buscar vídeos…" : "Artista, álbum ou música", text: $query).textFieldStyle(.roundedBorder).autocorrectionDisabled().submitLabel(.search).onSubmit(run)
                Button("Buscar", action: run).buttonStyle(.gcpPrimary).disabled(net.state != .online)
            }
        }
    }
    private func run() { expanded = []; if mode == .folders { mode = .tracks }; Task { await net.search(query, video: video) } }

    // MARK: Transferências

    private var transfers: some View {
        card {
            HStack {
                Text("Downloads").font(.headline); Spacer()
                if net.transfers.contains(where: \.finished) { Button("Limpar concluídos") { net.clearFinished() }.buttonStyle(.gcp) }
            }
            ForEach(net.transfers.prefix(100)) { t in
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(t.name).font(.subheadline.weight(.medium)).lineLimit(1)
                        if t.state != .done, t.state != .cancelled { ProgressView(value: t.size > 0 ? min(1, Double(t.done) / Double(t.size)) : 0).accessibilityLabel(Text("Progresso")) }
                        Text(status(t)).font(.caption.monospacedDigit()).foregroundStyle(palette.dim).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    if let item = t.itemID.flatMap({ library.item($0) }) { NetIconButton("Tocar", "play.circle") { open(item) } }
                    if t.state == .error || t.state == .cancelled { NetIconButton(t.error == "paused" ? "Continuar" : "Tentar de novo", t.error == "paused" ? "play.fill" : "arrow.clockwise") { net.retry(t.id) } }
                    if !t.finished {
                        NetIconButton("Pausar", "pause.fill") { net.pause(t.id) }
                        NetIconButton("Cancelar", "xmark") { net.cancel(t.id) }
                    }
                }
            }
        }
    }
    private func status(_ t: P2PTransfer) -> String {
        let bytes = NetMedia.bytes(t.done) + " / " + NetMedia.bytes(t.size)
        switch t.state {
        case .connecting: return L("Conectando ao usuário")
        case .queued: return L("Na fila") + (t.place.map { " · " + L("posição {0}", $0) } ?? "") + " · " + t.user
        case .starting: return L("Iniciando")
        case .downloading:
            let left = t.speed > 0 ? NetMedia.clock(Double(t.size - t.done) / t.speed) : ""
            return [bytes, t.speed > 0 ? NetMedia.bytes(Int64(t.speed)) + "/s" : "", left.isEmpty ? "" : L("faltam {0}", left)].filter { !$0.isEmpty }.joined(separator: " · ")
        case .done: return L("Concluído") + " · " + NetMedia.bytes(t.size)
        case .cancelled: return L("Cancelado")
        case .error:
            switch t.error {
            case "paused": return L("Pausado") + " · " + bytes
            case "interrupted": return L("Interrompido: a parte baixada foi guardada") + " · " + bytes
            case "peer-offline": return L("Usuário offline ou sem resposta")
            default: return L("Falhou") + (t.error.isEmpty ? "" : " · " + t.error)
            }
        }
    }

    // MARK: Resultados

    @ViewBuilder private var results: some View {
        ChoiceChips(options: [(Mode.tracks, net.video ? "Vídeos" : "Faixas"), (.albums, "Álbuns"), (.folders, "Pastas")], selection: $mode)
        if mode == .folders { folders }
        else if net.searchedAt != nil {
            HStack(spacing: 10) {
                if !net.video { ChoiceChips(options: [(P2PStore.Format.all, "Todos"), (.lossless, "Sem perda"), (.mp3, "MP3")], selection: $net.format) } else { Spacer() }
                Menu {
                    Picker("Ordenar", selection: $net.sort) { ForEach(P2PStore.Sort.allCases, id: \.self) { Text(L($0.rawValue)).tag($0) } }
                    Toggle("Só com vaga livre", isOn: $net.freeOnly)
                } label: { Label("Ordenar e filtrar", systemImage: "line.3.horizontal.decrease.circle").labelStyle(.iconOnly).frame(width: 44, height: 44) }
            }
            Text(L("{0} resultado(s) de {1} usuário(s)", net.results.count, net.userCount)).font(.subheadline).foregroundStyle(palette.dim)
            if net.shown.isEmpty {
                HStack { if net.waitingResults { ProgressView() }; Text(L(net.waitingResults ? "Procurando na rede… os resultados chegam aos poucos" : "Nenhum resultado. Tente menos palavras.")) }.foregroundStyle(palette.dim)
            } else if mode == .albums {
                ForEach(net.albums) { album($0) }
            } else { ForEach(net.shown.prefix(400)) { hit($0) } }
        }
    }
    private func quality(_ f: P2PFile) -> some View {
        Text(P2PQuality.label(f)).font(.caption.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 3)
            .background(P2PQuality.lossless.contains(f.ext) ? palette.selection : palette.surface, in: Capsule())
    }
    private func slot(_ free: Bool, _ queue: Int) -> String { free ? L("Vaga livre") : L("Fila: {0}", queue) }

    private func hit(_ h: P2PHit) -> some View {
        let subs = NetMedia.isVideo(h.item.ext) ? net.subtitles(for: h).count : 0
        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 3) {
                Text(h.item.name).font(.subheadline.weight(.medium)).lineLimit(2)
                Text((P2PNames.parts(h.item.folder).last ?? "") + " · " + h.user).font(.caption).foregroundStyle(palette.dim).lineLimit(1)
                HStack(spacing: 6) {
                    quality(h.item)
                    Text([NetMedia.clock(Double(h.item.duration)), NetMedia.bytes(h.item.size), slot(h.free, h.queue), h.speed > 0 ? NetMedia.bytes(Int64(h.speed)) + "/s" : "", subs > 0 ? "CC \(subs)" : ""].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(palette.dim).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            NetIconButton(subs > 0 ? "Baixar com legendas" : "Baixar", "arrow.down.circle.fill") { net.download(h) }.foregroundStyle(palette.accent)
            Menu {
                Button("Baixar a pasta inteira (álbum)", systemImage: "square.stack") { net.queue(net.results.filter { $0.user == h.user && $0.item.folder == h.item.folder }.map(\.item), from: h.user) }
                Button("Explorar pastas deste usuário", systemImage: "folder") { browse(h.user, h.item.file) }
            } label: { Image(systemName: "ellipsis").frame(width: 40, height: 40) }.accessibilityLabel(Text("Mais"))
        }.padding(10).background(palette.panel, in: RoundedRectangle(cornerRadius: 10))
    }
    private func album(_ a: P2PAlbum) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button { if expanded.remove(a.id) == nil { expanded.insert(a.id) } } label: {
                    HStack {
                        Image(systemName: expanded.contains(a.id) ? "chevron.down" : "chevron.right").foregroundStyle(palette.accent)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(P2PStore.albumName(a.dir)).font(.subheadline.weight(.semibold)).lineLimit(2)
                            Text([L("{0} faixa(s)", a.tracks.count), NetMedia.bytes(a.size), slot(a.best.free, a.best.queue), a.user].joined(separator: " · ")).font(.caption).foregroundStyle(palette.dim).lineLimit(1)
                        }
                        Spacer(minLength: 0); quality(a.best.item)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
                NetIconButton("Baixar o álbum inteiro", "arrow.down.circle.fill") { net.queue(a.tracks.map(\.item), from: a.user) }.foregroundStyle(palette.accent)
                NetIconButton("Explorar pastas deste usuário", "folder") { browse(a.user, a.tracks[0].item.file) }
            }
            if expanded.contains(a.id) { ForEach(a.tracks) { hit($0) } }
        }.padding(10).background(palette.panel, in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: Pastas

    private func browse(_ name: String, _ file: String? = nil) { mode = .folders; explore = name; Task { await net.explore(name, at: file) } }

    @ViewBuilder private var folders: some View {
        HStack {
            TextField("Nome do usuário para explorar…", text: $explore).textFieldStyle(.roundedBorder).textInputAutocapitalization(.never).autocorrectionDisabled().onSubmit { browse(explore) }
            Button("Explorar") { browse(explore) }.buttonStyle(.gcp).disabled(explore.isEmpty)
        }
        if net.browsing { HStack { ProgressView(); Text(L("Carregando as pastas de {0}…", net.browseUser)) } }
        else if net.browseFailed { Text(L("Não foi possível abrir as pastas de {0} (usuário offline ou sem resposta).", net.browseUser)).foregroundStyle(palette.dim) }
        else if let node = net.node {
            card {
                HStack {
                    if !net.path.isEmpty { NetIconButton("Voltar uma pasta", "chevron.left") { net.path.removeLast() } }
                    VStack(alignment: .leading) {
                        Text(([net.browseUser] + net.path).joined(separator: " › ")).font(.subheadline.weight(.semibold)).lineLimit(3)
                        Text(L("{0} faixa(s)", node.count) + " · " + NetMedia.bytes(node.size)).font(.caption).foregroundStyle(palette.dim)
                    }
                    Spacer(minLength: 0)
                    NetIconButton("Atualizar", "arrow.clockwise") { browse(net.browseUser) }
                }
                HStack {
                    if !node.files.isEmpty { Button("Baixar esta pasta") { net.queue(node.files.filter { NetMedia.isMedia($0.ext) }, from: net.browseUser) }.buttonStyle(.gcpPrimary) }
                    if !node.kids.isEmpty, !net.path.isEmpty { Button("Baixar com subpastas") { net.queue(node.all.filter { NetMedia.isMedia($0.ext) }, from: net.browseUser) }.buttonStyle(.gcp) }
                }
                LazyVStack(spacing: 0) {
                    ForEach(node.folders.prefix(600)) { k in
                        Button { net.path = k.path } label: {
                            HStack { Image(systemName: "folder.fill").foregroundStyle(palette.accent); Text(k.name).font(.subheadline).lineLimit(1); Spacer(); Text("\(k.count)").font(.caption).foregroundStyle(palette.dim); Image(systemName: "chevron.right").font(.caption) }
                                .frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    ForEach(node.files.prefix(800), id: \.self) { f in
                        HStack {
                            Text(f.name).font(.subheadline).lineLimit(1); Spacer(minLength: 4); quality(f)
                            Text(NetMedia.bytes(f.size)).font(.caption).foregroundStyle(palette.dim)
                            if NetMedia.isMedia(f.ext) { NetIconButton("Baixar", "arrow.down.circle.fill") { net.queue([f], from: net.browseUser) }.foregroundStyle(palette.accent) }
                        }.frame(minHeight: 44)
                    }
                }
            }
        } else { Text("Escolha um usuário dos resultados ou digite um nome para navegar pelas pastas que ele compartilha.").foregroundStyle(palette.dim) }
    }
}
