import PDFKit
import SwiftUI

/// Texto de qualquer documento que o app sabe ler, tirado no próprio aparelho.
enum DocText {
    static func reads(_ e: FileEntry) -> Bool { !e.isFolder && ([.pdf, .text, .image].contains(e.kind) || ["docx", "pptx", "xlsx", "odt", "ods", "odp", "html", "htm", "rtf", "epub"].contains(e.ext)) }
    static func read(_ u: URL) throws -> String {
        let x = u.pathExtension.lowercased()
        switch x {
        case "pdf":
            let d = try PDFEngine.open(u), t = d.string ?? ""
            if t.trimmingCharacters(in: .whitespacesAndNewlines).count > 40 { return t }
            // Digitalização: reconhece as primeiras páginas.
            var o: [String] = []
            for i in 0..<min(20, d.pageCount) { try Task.checkCancellation(); if let p = d.page(at: i), let c = PDFEngine.render(p, scale: 2.5).cgImage { o.append(try PDFEngine.recognize(c).map(\.text).joined(separator: "\n")) } }
            return o.joined(separator: "\n\n")
        case "docx", "pptx", "xlsx", "odt", "ods", "odp", "epub":
            let d = try TempFolder.make(); defer { try? FileManager.default.removeItem(at: d) }
            try ZipArchive.extract(u, to: d)
            let all = (FileManager.default.enumerator(at: d, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            let want = all.filter { f in let r = f.path.dropFirst(d.path.count); switch x { case "docx": return r.hasSuffix("word/document.xml"); case "pptx": return r.contains("ppt/slides/slide") && f.pathExtension == "xml"; case "xlsx": return r.hasSuffix("sharedStrings.xml") || r.contains("worksheets/sheet"); case "epub": return ["xhtml", "html", "htm"].contains(f.pathExtension); default: return f.lastPathComponent == "content.xml" } }
            return want.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.map(strip).joined(separator: "\n\n")
        case "html", "htm": return strip(TextFile.read(u)?.text ?? "")
        case "rtf": return try NSAttributedString(url: u, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil).string
        default: return TextFile.read(u)?.text ?? ""
        }
    }
    static func strip(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "(?is)<(script|style)[^>]*>.*?</\\1>", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "(?i)</(w:p|a:p|text:p|text:h|p|div|li|h\\d|tr|row)>|<br\\s*/?>", with: "\n", options: .regularExpression).replacingOccurrences(of: "(?i)</(w:tc|td|c|v|si)>|<w:tab/>", with: "\t", options: .regularExpression).replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (a, b) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&#39;", "'"), ("&nbsp;", " "), ("&amp;", "&")] { t = t.replacingOccurrences(of: a, with: b) }
        return t.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum DocTask: String, CaseIterable, Identifiable {
    case summary, points, translate, review, table, reply
    var id: Self { self }
    var title: String { switch self { case .summary: "Resumir"; case .points: "Prazos e tarefas"; case .translate: "Traduzir"; case .review: "Revisar texto"; case .table: "Extrair em tabela"; case .reply: "Redigir resposta" } }
    var icon: String { switch self { case .summary: "text.line.first.and.arrowtriangle.forward"; case .points: "checklist"; case .translate: "character.bubble.fill"; case .review: "text.badge.checkmark"; case .table: "tablecells.fill"; case .reply: "envelope.open.fill" } }
    var color: UInt32 { switch self { case .summary: 0x8b6cf0; case .points: 0x2fb457; case .translate: 0x0a9bd6; case .review: 0xf2773a; case .table: 0x34a07a; case .reply: 0x3f86f7 } }
    var prompt: String {
        switch self {
        case .summary: L("Resuma este conteúdo com os pontos principais e a conclusão.")
        case .points: L("Liste prazos, datas, valores, responsáveis e tarefas que aparecem no conteúdo.")
        case .translate: L("Traduza o conteúdo para português do Brasil. Se já estiver em português, traduza para inglês.")
        case .review: L("Revise ortografia, gramática e clareza. Mostre o texto corrigido e depois a lista de mudanças.")
        case .table: L("Extraia os dados do conteúdo em uma tabela CSV com cabeçalho.")
        case .reply: L("Escreva uma resposta formal e curta a este documento.")
        }
    }
}

@MainActor
final class DocChat: ObservableObject {
    struct Line: Identifiable { enum Kind { case user, bot, event, error }; let id = UUID(); let kind: Kind; let text: String }
    @Published private(set) var lines: [Line] = []
    @Published private(set) var busy = false
    @Published private(set) var note: String?
    /// Ação esperando o sim do usuário.
    @Published private(set) var ask: ExplorerAgent.Ask?
    private var answer: CheckedContinuation<Bool, Never>?
    private var history: [AIMessage] = [], task: Task<Void, Never>?, sent = false
    let files: [FileEntry], agent = ExplorerAgent()
    /// Troca do modelo por respostas prontas, nos testes.
    var model: ((String, [AIMessage], [AITool]) async throws -> AIReply)?
    init(_ f: [FileEntry]) { files = f; agent.confirm = { [weak self] q in await self?.wait(q) ?? false } }
    /// Conversas recentes: fechar o painel não perde o que foi dito.
    private static var recent: [(key: [String], chat: DocChat)] = []
    static func of(_ f: [FileEntry]) -> DocChat {
        let k = f.map(\.id); if let c = recent.first(where: { $0.key == k })?.chat { return c }
        let c = DocChat(f); recent.insert((k, c), at: 0); if recent.count > 8 { recent.removeLast() }; return c
    }
    /// Limite de texto por conversa, para caber na maioria dos modelos.
    nonisolated static let limit = 160_000
    private func wait(_ q: ExplorerAgent.Ask) async -> Bool {
        await withTaskCancellationHandler { await withCheckedContinuation { c in if Task.isCancelled { c.resume(returning: false) } else { answer = c; withAnimation { ask = q } } } } onCancel: { Task { @MainActor in self.reply(false) } }
    }
    func reply(_ yes: Bool) { guard let a = answer else { return }; answer = nil; withAnimation { ask = nil }; a.resume(returning: yes) }
    func clear() { stop(); lines = []; history = []; note = nil; sent = false }

    func send(_ t: String, provider: String, model name: String) {
        let t = t.trimmingCharacters(in: .whitespacesAndNewlines); guard !t.isEmpty, !busy else { return }
        lines.append(Line(kind: .user, text: t)); busy = true
        let call = model ?? { try await AIClient.chat(provider: provider, model: name, system: $0, messages: $1, tools: $2) }
        task = Task {
            defer { busy = false }
            do { try await talk(t, provider, call) } catch {
                if error is CancellationError || (error as? URLError)?.code == .cancelled { lines.append(Line(kind: .event, text: L("Cancelado"))) } else { lines.append(Line(kind: .error, text: error.localizedDescription)) }
            }
        }
    }
    private func talk(_ t: String, _ provider: String, _ call: (String, [AIMessage], [AITool]) async throws -> AIReply) async throws {
        var m = AIMessage(role: .user, text: t); let docs = files.filter(DocText.reads)
        if !sent, !docs.isEmpty {
            var urls: [URL] = []; for e in docs { urls.append(try await CloudCache.local(e)) }
            let all = urls, r = try await Task.detached { () throws -> (String, [Data]) in
                var o = "", im: [Data] = []
                for u in all { try LocalSource.read(u) { f in if FileKind.of(f.pathExtension.lowercased()) == .image { if let c = ScanEngine.load(f, 1600), let j = UIImage(cgImage: c).jpegData(compressionQuality: 0.8) { im.append(j) } } else { o += "\n\n=== \(f.lastPathComponent) ===\n" + (try DocText.read(f)) } } }
                return (o, im)
            }.value
            if r.0.count > Self.limit { note = L("O documento é longo: só o começo foi enviado.") }
            m.text += r.0.isEmpty ? "" : "\n\n<documentos>\(r.0.prefix(Self.limit))\n</documentos>"; m.images = r.1
        }
        m.text += "\n\n<contexto>" + Self.json(agent.context(files)) + "</contexto>"
        var work = history + [m], tools = ExplorerAgent.tools, spoke = false
        for round in 0..<16 {
            try Task.checkCancellation()
            let r: AIReply
            do { r = try await call(ExplorerAgent.system, work, tools) } catch let e as AIError where round == 0 && !tools.isEmpty && e.text.range(of: "tool|function", options: [.regularExpression, .caseInsensitive]) != nil {
                // Modelo sem suporte a ações: continua só como conversa.
                tools = []; note = L("Este modelo só conversa. Para ele agir nos arquivos, escolha outro em IA e modelos."); r = try await call(ExplorerAgent.system, work, [])
            }
            work.append(AIMessage(role: .assistant, text: r.text, calls: r.calls, raw: r.raw, rawProvider: provider))
            if !r.text.isEmpty { lines.append(Line(kind: .bot, text: r.text)); spoke = true }
            if r.calls.isEmpty { break }
            for c in r.calls {
                try Task.checkCancellation(); let label = L(ExplorerAgent.labels[c.name] ?? c.name); var out: [String: Any]
                do {
                    out = try await agent.run(c.name, c.args, files: files)
                    if out["declined"] != nil { lines.append(Line(kind: .event, text: L("Você não autorizou. Nada mudou."))) } else if out["ok"] as? Bool == false { lines.append(Line(kind: .error, text: label + ": " + (out["error"] as? String ?? L("não deu certo")))) } else { lines.append(Line(kind: .event, text: label)) }
                } catch is CancellationError { throw CancellationError() } catch { out = ["ok": false, "error": error.localizedDescription, "note": "This action was NOT done."]; lines.append(Line(kind: .error, text: label + ": " + error.localizedDescription)) }
                work.append(AIMessage(role: .tool, text: Self.json(out), callID: c.id, toolName: c.name))
            }
        }
        guard spoke else { throw AIError(text: L("O modelo não respondeu. Tente outro em IA e modelos.")) }
        sent = true; history = work
        // Conversa longa: guarda o começo, que tem o documento, e as mensagens mais novas.
        if history.count > 60 { history = [history[0], AIMessage(role: .assistant, text: "Ok.")] + history.suffix(40).drop { $0.role != .user } }
    }
    private static func json(_ v: [String: Any]) -> String { (try? JSONSerialization.data(withJSONObject: v, options: .withoutEscapingSlashes)).map { String(decoding: $0, as: UTF8.self) } ?? "{}" }
    func stop() { task?.cancel(); reply(false) }
}

struct DocAssistantView: View {
    let files: [FileEntry], first: DocTask?
    var docked = false
    var close: (() -> Void)?
    @StateObject private var chat: DocChat
    @State private var text = ""
    @State private var began = false
    @State private var setup = false
    @AppStorage("ai.provider") private var provider = ""
    @AppStorage("ai.model") private var model = ""
    @AppStorage("ai.ok") private var accepted = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var p
    init(files: [FileEntry], first: DocTask?, docked: Bool = false, close: (() -> Void)? = nil) { self.files = files; self.first = first; self.docked = docked; self.close = close; _chat = StateObject(wrappedValue: DocChat.of(files)) }
    private var ready: Bool { !model.isEmpty && AIProvider.find(provider)?.configured == true }
    private var who: String { AIProvider.find(provider)?.name ?? "" }
    private static let ideas: [(String, String, String)] = [("Organizar a pasta", "folder.badge.gearshape", "Olhe a pasta atual e proponha uma organização em subpastas por assunto. Depois mova os arquivos."), ("Maiores arquivos", "chart.bar.fill", "Quais são os maiores arquivos do aparelho e quais eu poderia apagar?"), ("Nomes padronizados", "pencil", "Padronize os nomes dos arquivos selecionados, ou da pasta atual, com data e assunto."), ("Etiquetar por assunto", "tag.fill", "Etiquete os arquivos da pasta atual por assunto, com cores diferentes."), ("Pasta de projeto", "folder.fill.badge.plus", "Crie aqui uma pasta de projeto com subpastas para Contratos, Orçamento, Fotos e Prestação de contas, com cores e ícones.")]
    var body: some View {
        Group {
            if docked { VStack(spacing: 0) { head; talk }.background(p.background.ignoresSafeArea()).sheet(isPresented: $setup) { NavigationStack { AISetupView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Concluir") { setup = false } } } }.themed() } }
            else {
                NavigationStack {
                    talk.background(p.background).navigationTitle("Assistente").navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Fechar") { if let close { close() } else { chat.stop(); dismiss() } } }
                            ToolbarItem(placement: .primaryAction) { Menu("Opções", systemImage: "ellipsis.circle") { NavigationLink { AISetupView() } label: { Label("IA e modelos", systemImage: "slider.horizontal.3") }; Button("Nova conversa", systemImage: "square.and.pencil") { chat.clear() } } }
                        }
                }
            }
        }.onAppear { if !began, let first, ready, accepted == provider { began = true; go(first.prompt) } }
    }
    /// Ao lado do conteúdo o painel tem barra própria, separada da barra da tela.
    private var head: some View {
        HStack(spacing: 4) {
            Label("Assistente", systemImage: "sparkles").font(.headline).foregroundStyle(p.text); Spacer()
            Menu { Button("IA e modelos", systemImage: "slider.horizontal.3") { setup = true }; Button("Nova conversa", systemImage: "square.and.pencil") { chat.clear() } } label: { Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44) }.accessibilityLabel("Opções")
            Button { close?() } label: { Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(p.dim).frame(width: 44, height: 44) }.accessibilityLabel("Fechar assistente")
        }.padding(.leading, 16).padding(.trailing, 6).frame(height: 54)
    }
    private var talk: some View {
        VStack(spacing: 0) {
            if files.isEmpty { ContextBar(pane: Explorer.shared.active) } else { ScrollView(.horizontal, showsIndicators: false) { HStack { ForEach(files) { f in Label(f.name, systemImage: f.kind.icon).font(.caption.weight(.medium)).lineLimit(1).padding(.horizontal, 12).padding(.vertical, 7).background(p.surface, in: Capsule()) } }.padding(.horizontal).padding(.vertical, 8) }.background(p.panel) }
            ScrollViewReader { r in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if chat.lines.isEmpty { intro }
                        ForEach(chat.lines) { l in bubble(l) }
                        if let q = chat.ask { question(q) }
                        if let n = chat.note { Label(n, systemImage: "info.circle").font(.caption).foregroundStyle(p.dim) }
                        if chat.busy, chat.ask == nil { HStack { ProgressView(); Button("Cancelar") { chat.stop() }.font(.caption) } }
                        Color.clear.frame(height: 1).id("fim")
                    }.padding(16).frame(maxWidth: 820).frame(maxWidth: .infinity)
                }.onChange(of: chat.lines.count) { withAnimation { r.scrollTo("fim") } }.onChange(of: chat.ask?.title) { withAnimation { r.scrollTo("fim") } }.onAppear { r.scrollTo("fim") }
            }
            if ready {
                ScrollView(.horizontal, showsIndicators: false) { HStack { if files.contains(where: DocText.reads) { ForEach(DocTask.allCases) { t in Button(L(t.title), systemImage: t.icon) { go(t.prompt) }.buttonStyle(.gcp) } } else { ForEach(Self.ideas, id: \.0) { t in Button(L(t.0), systemImage: t.1) { go(L(t.2)) }.buttonStyle(.gcp) } } }.padding(.horizontal) }.disabled(chat.busy)
                HStack(alignment: .bottom) {
                    TextField(files.isEmpty ? "Peça ou pergunte algo…" : "Pergunte sobre o arquivo…", text: $text, axis: .vertical).lineLimit(1...6).padding(11).background(p.surface, in: RoundedRectangle(cornerRadius: 14))
                    Button("Enviar", systemImage: "arrow.up.circle.fill") { let t = text; text = ""; go(t) }.labelStyle(.iconOnly).font(.largeTitle).disabled(chat.busy || text.trimmingCharacters(in: .whitespaces).isEmpty)
                }.padding(12)
            }
        }
    }
    private var intro: some View {
        VStack(spacing: 14) {
            Image(systemName: "sparkles").font(.system(size: 42)).foregroundStyle(p.accent)
            Text(files.isEmpty ? "Como posso ajudar?" : "O que fazer com este arquivo?").font(.title2.bold()).multilineTextAlignment(.center)
            Text("Pergunte sobre o conteúdo ou peça ações: buscar, organizar, renomear, etiquetar, juntar PDFs, abrir ferramentas. Antes de apagar, mover ou enviar, você confirma.").font(.footnote).foregroundStyle(p.dim).multilineTextAlignment(.center)
            if ready { Text(L("{0} · {1}", who, model)).font(.footnote).foregroundStyle(p.dim); if accepted != provider { Text(L("Seu pedido, os nomes dos arquivos e o conteúdo lido serão enviados para {0}, com a sua chave.", who)).font(.footnote).foregroundStyle(p.dim).multilineTextAlignment(.center); if let first { Button(L(first.title)) { go(first.prompt) }.buttonStyle(.gcpPrimary) } } }
            else { Text("Use a sua própria chave. Há opções gratuitas, como Google Gemini e Groq.").foregroundStyle(p.dim).multilineTextAlignment(.center); if docked { Button("Configurar IA") { setup = true }.buttonStyle(.gcpPrimary) } else { NavigationLink("Configurar IA") { AISetupView() }.buttonStyle(.gcpPrimary) } }
        }.frame(maxWidth: .infinity).padding(.vertical, 40)
    }
    @ViewBuilder private func bubble(_ l: DocChat.Line) -> some View {
        switch l.kind {
        case .event: Label(l.text, systemImage: "checkmark.circle.fill").font(.caption.weight(.medium)).foregroundStyle(p.dim)
        case .error: Label(l.text, systemImage: "exclamationmark.triangle.fill").font(.caption.weight(.medium)).foregroundStyle(.red)
        default:
            let mine = l.kind == .user
            VStack(alignment: .leading, spacing: 8) {
                Text(l.text).textSelection(.enabled)
                if !mine { HStack(spacing: 16) { Button("Copiar", systemImage: "doc.on.doc") { UIPasteboard.general.string = l.text; Busy.shared.say(L("Copiado")) }; Button("Salvar como texto", systemImage: "square.and.arrow.down") { save(l.text) } }.font(.caption.weight(.medium)) }
            }.padding(13).foregroundStyle(mine ? p.background : p.text).background(mine ? p.accent : p.surface, in: RoundedRectangle(cornerRadius: 18)).padding(mine ? .leading : .trailing, 34).frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
        }
    }
    private func question(_ q: ExplorerAgent.Ask) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(q.title, systemImage: q.destructive ? "exclamationmark.triangle.fill" : "questionmark.circle.fill").font(.headline).foregroundStyle(q.destructive ? .red : p.text)
            if !q.detail.isEmpty { Text(q.detail).font(.footnote).foregroundStyle(p.dim).textSelection(.enabled) }
            HStack { Button("Não") { chat.reply(false) }.buttonStyle(.gcp); Button(q.button, role: q.destructive ? .destructive : nil) { chat.reply(true) }.buttonStyle(.gcpPrimary) }
        }.padding(15).frame(maxWidth: .infinity, alignment: .leading).background(p.surface, in: RoundedRectangle(cornerRadius: 18)).overlay(RoundedRectangle(cornerRadius: 18).stroke(q.destructive ? .red.opacity(0.6) : p.accent, lineWidth: 1.5)).accessibilityElement(children: .contain).accessibilityIdentifier("confirmar")
    }
    private func go(_ t: String) { began = true; accepted = provider; chat.send(t, provider: provider, model: model) }
    private func save(_ t: String) {
        do { let d = try TempFolder.make(), u = d.appendingPathComponent((files.first.map { ($0.name as NSString).deletingPathExtension + " - " } ?? "") + L("Assistente") + ".txt"); try Data(t.utf8).write(to: u); Transfers.shared.save([u], to: Explorer.shared.output, title: u.lastPathComponent, cleanup: d); Busy.shared.say(L("Salvo")) } catch { Busy.shared.say(error.localizedDescription) }
    }
    /// Sobre o que o pedido vai agir quando nenhum arquivo está aberto.
    private struct ContextBar: View {
        @ObservedObject var pane: Pane
        @Environment(\.palette) private var p
        var body: some View { HStack { Image(systemName: "scope"); Text(pane.picked.isEmpty ? L("Agindo em {0}", pane.folder.name) : L("{0} selecionados", pane.picked.count)).lineLimit(1); Spacer() }.font(.caption.weight(.medium)).foregroundStyle(p.dim).padding(.horizontal, 16).padding(.vertical, 9).background(p.panel) }
    }
}
