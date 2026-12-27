import AVKit
import SwiftUI

/// Baixar & Separar: links abertos, rede P2P e separação de voz.
struct DownloadsView: View {
    enum Tab: Hashable { case download, separate, p2p }
    @ObservedObject var library: MediaLibrary
    /// Abre o item na tela própria do app; sem isso, usa a prévia desta tela.
    var openItem: ((MediaItem) -> Void)? = nil
    @ObservedObject private var center = DownloadCenter.shared
    @State private var tab = Tab.download
    @State private var preview: MediaItem?
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            Picker("Seções", selection: $tab) {
                Text("Baixar").tag(Tab.download); Text("Voz e stems").tag(Tab.separate); Text("Rede P2P").tag(Tab.p2p)
            }.pickerStyle(.segmented).readable(520).padding(.horizontal).padding(.vertical, 10)
            switch tab {
            case .download: LinkDownloads(library: library, open: open)
            case .separate: SeparatePicker(library: library)
            case .p2p: P2PView(library: library, open: open)
            }
        }
        .background(palette.background)
        .navigationTitle("Baixar & Separar")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if center.incoming != nil { tab = .download } }
        .onChange(of: center.incoming) { _, v in if v != nil { tab = .download } }
        .sheet(item: $preview) { DownloadPreview(item: $0, library: library).themed() }
    }
    private func open(_ item: MediaItem) { if let openItem { openItem(item) } else { preview = item } }
}

private struct DownloadPreview: View {
    let item: MediaItem
    let library: MediaLibrary
    @State private var player: AVPlayer?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if let player { VideoPlayer(player: player).frame(minHeight: 220) }
                if !NetMedia.playable(item.ext) {
                    Text("Este formato foi guardado como veio da fonte; o player do sistema pode não abrir.").font(.footnote).multilineTextAlignment(.center)
                }
                ShareLink(item: library.file(for: item)).frame(minHeight: 40)
                Spacer(minLength: 0)
            }
            .padding()
            .navigationTitle(item.originalName).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } }
        }
        .onAppear { let p = AVPlayer(url: library.file(for: item)); player = p; p.play() }
        .onDisappear { player?.pause() }
    }
}

private struct NetCard<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.palette) private var palette
    var body: some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14).background(palette.panel, in: RoundedRectangle(cornerRadius: 14))
    }
}

struct NetIconButton: View {
    let title: String, icon: String
    var role: ButtonRole?
    let action: () -> Void
    init(_ title: String, _ icon: String, role: ButtonRole? = nil, action: @escaping () -> Void) { self.title = title; self.icon = icon; self.role = role; self.action = action }
    var body: some View {
        Button(role: role, action: action) { Image(systemName: icon).frame(width: 40, height: 40).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(Text(L(title))).help(L(title))
    }
}

// MARK: Links

private struct LinkDownloads: View {
    @ObservedObject var library: MediaLibrary
    let open: (MediaItem) -> Void
    @ObservedObject private var center = DownloadCenter.shared
    @Environment(\.palette) private var palette
    @Environment(\.roomy) private var roomy
    @State private var link = ""
    @State private var info: NetLinkInfo?
    @State private var parent: NetLinkInfo?
    @State private var problem = ""
    @State private var task: Task<Void, Never>?
    @State private var options = DownloadCenter.preferences
    @State private var subtitles: Set<String> = []
    @State private var chosen: Set<UUID> = []
    @State private var filter = ""

    var body: some View {
        Group {
            if roomy {
                HStack(alignment: .top, spacing: 0) {
                    ScrollView { source.padding() }
                    Divider()
                    ScrollView { queue.padding() }.frame(maxWidth: 420)
                }
            } else {
                ScrollView { VStack(spacing: 14) { source; queue }.readable().padding() }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear(perform: takeIncoming)
        .onChange(of: center.incoming) { _, _ in takeIncoming() }
        .onChange(of: options) { _, v in DownloadCenter.preferences = v }
        .onDisappear { task?.cancel(); task = nil }
    }

    private var source: some View {
        VStack(spacing: 14) {
            NetCard {
                HStack(spacing: 8) {
                    TextField("Cole um link de mídia, HLS, podcast (RSS) ou página…", text: $link)
                        .textFieldStyle(.roundedBorder).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(.search).onSubmit { inspect(link) }
                    PasteButton(payloadType: String.self) { if let s = $0.first { link = s; inspect(s) } }.labelStyle(.iconOnly)
                }
                if task != nil {
                    HStack { ProgressView(); Text("Analisando…"); Spacer(); Button("Cancelar") { task?.cancel(); task = nil }.buttonStyle(.gcp) }
                } else {
                    Button { inspect(link) } label: { Label("Analisar link", systemImage: "magnifyingglass") }
                        .buttonStyle(.gcpPrimary).disabled(link.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if !problem.isEmpty { Label(problem, systemImage: "exclamationmark.triangle").font(.subheadline).foregroundStyle(palette.text) }
                else { Text("Funciona com arquivos diretos, listas HLS e DASH sem proteção, podcasts, Internet Archive, Wikimedia Commons, PeerTube e páginas que publicam a mídia abertamente. Baixe apenas conteúdos que você tem o direito de usar.")
                    .font(.footnote).foregroundStyle(palette.dim) }
            }
            NetCard { Text("Salvar em").font(.headline); SaveFoldersPanel(kinds: [.videos, .music]) }
            if let info { if info.isPlaylist { playlist(info) } else { single(info) } }
        }
    }

    private func header(_ info: NetLinkInfo) -> some View {
        HStack(alignment: .top, spacing: 12) {
            if let t = info.thumbnail {
                AsyncImage(url: t) { $0.resizable().scaledToFill() } placeholder: { palette.deep }
                    .frame(width: 128, height: 80).clipShape(RoundedRectangle(cornerRadius: 8)).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(info.title).font(.headline).lineLimit(3)
                Text([info.uploader, NetMedia.clock(info.duration)].filter { !$0.isEmpty }.joined(separator: " · ")).font(.subheadline).foregroundStyle(palette.dim).lineLimit(2)
            }
        }
    }
    private var modePicker: some View {
        Picker("Modo", selection: $options.mode) {
            Text("Vídeo").tag(NetOptions.Mode.video)
            Text("Música / Áudio").tag(NetOptions.Mode.audio)
        }.pickerStyle(.segmented)
    }
    private func audioFormats(_ sources: [NetSource]) -> [(String, String)] {
        var list = [("best", "Original (sem recompressão)"), ("flac", "FLAC"), ("wav", "WAV"), ("m4a", "M4A")]
        if sources.contains(where: { $0.ext == "mp3" && !$0.hasVideo }) { list.append(("mp3", "MP3")) }
        return list
    }

    @ViewBuilder private func single(_ info: NetLinkInfo) -> some View {
        NetCard {
            if parent != nil { Button { self.info = parent; parent = nil } label: { Label("Voltar à lista", systemImage: "chevron.left") }.buttonStyle(.gcp) }
            header(info)
            if info.hasVideo { modePicker }
            if options.mode == .video, info.hasVideo {
                if !info.heights.isEmpty {
                    Text("Resolução").font(.subheadline).foregroundStyle(palette.dim)
                    ChoiceChips(options: [(0, "Melhor")] + info.heights.map { ($0, "\($0)p") }, selection: Binding(get: { info.heights.contains(options.height) ? options.height : 0 }, set: { options.height = $0 }))
                }
                if info.videoFormats.count > 1 {
                    Text("Formato").font(.subheadline).foregroundStyle(palette.dim)
                    ChoiceChips(options: info.videoFormats.map { ($0, $0.uppercased()) }, selection: Binding(get: { info.videoFormats.contains(options.videoFormat) ? options.videoFormat : info.videoFormats[0] }, set: { options.videoFormat = $0 }))
                }
                if !info.subtitles.isEmpty {
                    Text("Legendas disponíveis").font(.subheadline).foregroundStyle(palette.dim)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack { ForEach(info.subtitles) { s in
                            Button(s.label) { if subtitles.remove(s.id) == nil { subtitles.insert(s.id) } }
                                .buttonStyle(GCPButtonStyle(primary: subtitles.contains(s.id)))
                                .accessibilityAddTraits(subtitles.contains(s.id) ? .isSelected : [])
                        } }
                    }
                    Toggle("Embutir legendas no vídeo", isOn: $options.embedSubtitles)
                }
            } else {
                Text("Formato de áudio").font(.subheadline).foregroundStyle(palette.dim)
                ChoiceChips(options: audioFormats(info.sources), selection: $options.audioFormat)
                if !info.audioDetail.isEmpty { Text(info.audioDetail).font(.footnote).foregroundStyle(palette.dim) }
            }
            let o = effective(info), pick = o.pick(info.sources)
            if let pick {
                Text([pick.kind == .direct ? pick.ext.uppercased() : pick.kind == .hls ? "HLS → MP4" : "DASH → MP4", pick.height > 0 && o.mode == .video ? "\(pick.height)p" : "", pick.size > 0 ? NetMedia.bytes(pick.size) : ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.footnote).foregroundStyle(palette.dim)
            }
            Button {
                center.enqueue(info, options: o, subtitles: info.subtitles.filter { subtitles.contains($0.id) })
            } label: { Label(o.mode == .audio ? "Baixar Música" : "Baixar Vídeo", systemImage: "arrow.down.circle") }
                .buttonStyle(.gcpPrimary).disabled(pick == nil)
        }
    }
    /// A última escolha vale para o próximo link só quando ele a oferece.
    private func effective(_ info: NetLinkInfo) -> NetOptions {
        var o = options
        if !info.hasVideo { o.mode = .audio }
        if !info.heights.contains(o.height) { o.height = 0 }
        if !info.videoFormats.contains(o.videoFormat) { o.videoFormat = info.videoFormats.first ?? "mp4" }
        return o
    }

    @ViewBuilder private func playlist(_ info: NetLinkInfo) -> some View {
        let video = info.entries.contains { $0.sources.isEmpty || $0.sources.contains(where: \.hasVideo) }
        let list = filter.isEmpty ? info.entries : info.entries.filter { $0.title.localizedCaseInsensitiveContains(filter) }
        NetCard {
            header(info)
            Text(L("Lista com {0} itens", info.entries.count)).font(.subheadline.weight(.semibold))
            if video { modePicker }
            if options.mode == .audio || !video { ChoiceChips(options: audioFormats(info.entries.flatMap(\.sources)), selection: $options.audioFormat) }
            else {
                let heights = Array(Set(info.entries.flatMap(\.sources).map(\.height).filter { $0 > 0 })).sorted(by: >)
                if !heights.isEmpty { ChoiceChips(options: [(0, "Melhor")] + heights.map { ($0, "\($0)p") }, selection: Binding(get: { heights.contains(options.height) ? options.height : 0 }, set: { options.height = $0 })) }
            }
            HStack {
                Button {
                    let pick = chosen.isEmpty ? info.entries : info.entries.filter { chosen.contains($0.id) }
                    var o = options
                    if !video { o.mode = .audio }
                    let n = center.enqueue(pick.reversed(), from: info, options: o)
                    chosen = []; Busy.shared.say(L("{0} item(ns) na fila", n))
                } label: { Label(chosen.isEmpty ? L("Baixar toda a playlist") : L("Baixar {0} selecionado(s)", chosen.count), systemImage: "arrow.down.circle") }.buttonStyle(.gcpPrimary)
                if !chosen.isEmpty { Button("Limpar seleção") { chosen = [] }.buttonStyle(.gcp) }
            }
            if info.entries.count > 15 { TextField("Filtrar", text: $filter).textFieldStyle(.roundedBorder) }
            LazyVStack(spacing: 0) {
                ForEach(list) { e in
                    HStack(spacing: 8) {
                        NetIconButton(chosen.contains(e.id) ? "Desmarcar" : "Marcar", chosen.contains(e.id) ? "checkmark.circle.fill" : "circle") { if chosen.remove(e.id) == nil { chosen.insert(e.id) } }
                            .foregroundStyle(palette.accent)
                        Button { select(e, in: info) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(e.title).font(.subheadline.weight(.medium)).lineLimit(2).multilineTextAlignment(.leading)
                                    let d = [e.detail, NetMedia.clock(e.duration), e.tags.artist ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
                                    if !d.isEmpty { Text(d).font(.caption).foregroundStyle(palette.dim).lineLimit(1) }
                                }
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(palette.dim)
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    Divider().overlay(palette.text.opacity(0.08))
                }
            }
        }
    }

    private func select(_ e: NetEntry, in list: NetLinkInfo) {
        parent = list; subtitles = []
        if e.sources.isEmpty { inspect(e.url.absoluteString, keepParent: true); return }
        info = NetLinkInfo(entry: e, uploader: list.uploader)
    }
    private func takeIncoming() {
        guard let s = center.incoming else { return }
        center.incoming = nil; link = s; inspect(s)
    }
    private func inspect(_ raw: String, keepParent: Bool = false) {
        guard !raw.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        task?.cancel()
        if !keepParent { parent = nil; info = nil }
        problem = ""; subtitles = []; chosen = []; filter = ""
        task = Task {
            do {
                let found = try await NetInspector.inspect(raw)
                if Task.isCancelled { return }
                info = found
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                problem = NetError.describe(error)
                UIAccessibility.post(notification: .announcement, argument: problem)
            }
            task = nil
        }
    }

    // MARK: Fila

    private var queue: some View {
        NetCard {
            HStack {
                Text("Downloads").font(.headline)
                Spacer()
                if center.jobs.contains(where: \.finished) {
                    Button("Limpar lista") { cleared = center.clearFinished() }.buttonStyle(.gcp)
                } else if !cleared.isEmpty { Button("Desfazer") { center.restore(cleared); cleared = [] }.buttonStyle(.gcp) }
            }
            if center.jobs.isEmpty { Text("Os downloads aparecem aqui e vão para a biblioteca ou para a pasta escolhida.").font(.subheadline).foregroundStyle(palette.dim) }
            LazyVStack(spacing: 0) { ForEach(center.jobs) { j in row(j); Divider().overlay(palette.text.opacity(0.08)) } }
        }
    }
    @State private var cleared: [DownloadJob] = []

    private func row(_ j: DownloadJob) -> some View {
        HStack(spacing: 6) {
            Image(systemName: j.options.mode == .audio || j.source?.hasVideo == false ? "music.note" : "film").foregroundStyle(palette.accent).frame(width: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(j.title).font(.subheadline.weight(.medium)).lineLimit(2)
                if j.active || j.state == .paused { ProgressView(value: min(1, max(0, j.fraction))).accessibilityLabel(Text("Progresso")) }
                Text(status(j)).font(.caption.monospacedDigit()).foregroundStyle(palette.dim).lineLimit(3)
            }
            Spacer(minLength: 0)
            switch j.state {
            case .waiting, .inspecting, .downloading:
                NetIconButton("Pausar", "pause.fill") { center.pause(j.id) }
                NetIconButton("Cancelar", "xmark") { center.cancel(j.id) }
            case .paused:
                NetIconButton("Continuar", "play.fill") { center.resume(j.id) }
                NetIconButton("Cancelar", "xmark") { center.cancel(j.id) }
            case .processing: NetIconButton("Cancelar", "xmark") { center.cancel(j.id) }
            case .failed, .cancelled:
                NetIconButton("Tentar de novo", "arrow.clockwise") { center.retry(j.id) }
                NetIconButton("Remover da lista", "xmark") { center.remove(j.id) }
            case .done:
                if let item = center.item(for: j) {
                    NetIconButton("Abrir", "play.circle") { open(item) }
                    ShareLink(item: library.file(for: item)) { Image(systemName: "square.and.arrow.up").frame(width: 40, height: 40) }.accessibilityLabel(Text("Compartilhar"))
                }
                NetIconButton("Remover da lista", "xmark") { center.remove(j.id) }
            }
        }.padding(.vertical, 6)
    }
    private func status(_ j: DownloadJob) -> String {
        let percent = "\(Int(j.fraction * 100))%"
        switch j.state {
        case .waiting: return L("Na fila")
        case .inspecting: return L("Analisando…")
        case .downloading:
            if !j.message.isEmpty { return j.message }
            let size = j.total > 0 ? NetMedia.bytes(j.received) + " / " + NetMedia.bytes(j.total) : NetMedia.bytes(j.received)
            return [percent, size, j.speed > 0 ? NetMedia.bytes(Int64(j.speed)) + "/s" : "", j.eta.map { L("faltam {0}", NetMedia.clock(max(1, $0))) } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        case .paused: return L("Pausado") + " · " + percent
        case .processing: return (j.message.isEmpty ? L("Finalizando…") : j.message) + " · " + percent
        case .done: return [NetMedia.bytes(j.received), j.date.formatted(date: .abbreviated, time: .shortened), j.message].filter { !$0.isEmpty }.joined(separator: " · ")
        case .failed: return j.message.isEmpty ? L("Falha no download.") : j.message
        case .cancelled: return L("Download cancelado.")
        }
    }
}

// MARK: Separar

private struct SeparatePicker: View {
    @ObservedObject var library: MediaLibrary
    @Environment(\.roomy) private var roomy
    @Environment(\.horizontalSizeClass) private var size
    @Environment(\.palette) private var palette
    @State private var query = ""
    @State private var chosen: MediaItem?
    @State private var picking = false
    private var items: [MediaItem] { library.items.filter { $0.kind != .photo && (query.isEmpty || $0.originalName.localizedCaseInsensitiveContains(query)) } }

    var body: some View {
        ScrollView {
            NetCard {
                Text("Estúdio Rebalance — Separação Vocal e Mixagem").font(.headline)
                Text("Separe voz, bateria, baixo e outros instrumentos no próprio aparelho, sem internet e sem chave de IA.").font(.subheadline).foregroundStyle(palette.dim)
                (roomy || size == .regular ? AnyLayout(HStackLayout()) : AnyLayout(VStackLayout(alignment: .leading))) {
                    TextField("Escolha uma música ou vídeo da biblioteca…", text: $query).textFieldStyle(.roundedBorder)
                    Button { picking = true } label: { Label("Escolher arquivos", systemImage: "folder") }.buttonStyle(.gcp)
                }
                if items.isEmpty { Text("Nenhuma música ou vídeo na biblioteca.").font(.subheadline).foregroundStyle(palette.dim) }
                LazyVStack(spacing: 0) {
                    ForEach(items.prefix(300)) { i in
                        Button { chosen = i } label: {
                            HStack {
                                Image(systemName: i.kind.icon).foregroundStyle(palette.accent).frame(width: 26)
                                Text(i.originalName).font(.subheadline).lineLimit(1)
                                Spacer()
                                Text(NetMedia.clock(library.details(for: i).duration ?? 0)).font(.caption.monospacedDigit()).foregroundStyle(palette.dim)
                                Image(systemName: "waveform.badge.mic")
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Divider().overlay(palette.text.opacity(0.08))
                    }
                }
            }.readable().padding()
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.audio, .movie]) { r in
            do { let u = try r.get(); chosen = try library.importFile(u) } catch { library.error = error.localizedDescription }
        }
        .sheet(item: $chosen) { i in
            NavigationStack { VocalSeparationView(item: i, library: library).toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { chosen = nil } } } }
                .themed().busyOverlay()
        }
    }
}
