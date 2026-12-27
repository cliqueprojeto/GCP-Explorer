import SwiftUI
import UIKit

/// Com o que abrir cada tipo de arquivo. A escolha fica guardada por extensão.
enum Opener: String, Codable, CaseIterable, Identifiable {
    case viewer, player, photo, audio, reader, pdfEdit, pdfInk, text, archive, assistant, look, other
    var id: Self { self }
    var title: String {
        switch self {
        case .viewer: "Visualizador de mídia"; case .player: "Reprodutor simples"; case .photo: "Editor de fotos"; case .audio: "Editor de áudio"; case .reader: "Leitor de PDF"; case .pdfEdit: "Editor de PDF"; case .pdfInk: "PDF com caneta"
        case .text: "Editor de texto"; case .archive: "Conteúdo do compactado"; case .assistant: "Assistente"; case .look: "Visualização rápida"; case .other: "Outro app…"
        }
    }
    var icon: String {
        switch self {
        case .viewer: "photo.stack.fill"; case .player: "play.rectangle.fill"; case .photo: "slider.horizontal.3"; case .audio: "waveform.path"; case .reader: "doc.richtext.fill"; case .pdfEdit: "character.cursor.ibeam"; case .pdfInk: "pencil.tip.crop.circle"
        case .text: "text.alignleft"; case .archive: "archivebox.fill"; case .assistant: "sparkles"; case .look: "eye.fill"; case .other: "square.and.arrow.up.on.square"
        }
    }
    func fits(_ e: FileEntry) -> Bool {
        switch self {
        case .viewer: [.image, .video, .audio].contains(e.kind)
        case .player: e.kind == .video || e.kind == .audio
        case .photo: e.kind == .image
        case .audio: e.kind == .audio
        case .reader, .pdfEdit, .pdfInk: e.kind == .pdf
        case .text: [.text, .other].contains(e.kind) || ["svg", "html", "htm"].contains(e.ext)
        case .archive: Archive.ext.contains(e.ext)
        case .assistant: DocText.reads(e)
        case .look, .other: !e.isFolder
        }
    }
    @MainActor static func usual(_ e: FileEntry) -> Opener {
        switch e.kind { case .image, .video, .audio: .viewer; case .pdf: .reader; case .text: .text; case .archive: .archive; default: .look }
    }
    @MainActor static func options(_ e: FileEntry) -> [Opener] { allCases.filter { $0.fits(e) } }
}

@MainActor
final class Openers: ObservableObject {
    static let shared = Openers()
    @Published private(set) var map: [String: Opener] { didSet { UserDefaults.standard.set(try? JSONEncoder().encode(map), forKey: "ex.abrir") } }
    private init() { map = UserDefaults.standard.data(forKey: "ex.abrir").flatMap { try? JSONDecoder().decode([String: Opener].self, from: $0) } ?? [:] }
    func choice(_ e: FileEntry) -> Opener { map[e.ext].flatMap { $0.fits(e) ? $0 : nil } ?? Opener.usual(e) }
    /// Escolher o que o app já faz sozinho apaga a preferência.
    func set(_ o: Opener?, for e: FileEntry) { guard !e.ext.isEmpty else { return }; map[e.ext] = o == Opener.usual(e) ? nil : o }
    func forget(_ ext: String) { map[ext] = nil }
}

/// Entrega o arquivo a outro app instalado, com a cópia aberta no lugar quando ele permite.
@MainActor
final class OtherApps: NSObject, @preconcurrency UIDocumentInteractionControllerDelegate {
    static let shared = OtherApps()
    private var held: UIDocumentInteractionController?
    static var top: UIViewController? {
        let w = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.sorted { $0.activationState.rawValue > $1.activationState.rawValue }.flatMap(\.windows).first(where: \.isKeyWindow)
        var c = w?.rootViewController; while let n = c?.presentedViewController, !n.isBeingDismissed { c = n }; return c
    }
    func open(_ u: URL) {
        guard let v = Self.top?.view else { return }
        let d = UIDocumentInteractionController(url: u); d.delegate = self; held = d
        let r = CGRect(x: v.bounds.midX - 1, y: v.bounds.midY - 1, width: 2, height: 2)
        if !d.presentOpenInMenu(from: r, in: v, animated: true) { if !d.presentOptionsMenu(from: r, in: v, animated: true) { Busy.shared.say(L("Nenhum outro app abre este tipo de arquivo.")) } }
    }
    func documentInteractionControllerDidDismissOpenInMenu(_: UIDocumentInteractionController) {}
    /// Mostra o item na pasta dele, no app Arquivos.
    static func reveal(_ u: URL) {
        var c = URLComponents(url: u, resolvingAgainstBaseURL: false); c?.scheme = "shareddocuments"
        if let l = c?.url { UIApplication.shared.open(l) { if !$0 { Busy.shared.say(L("Não foi possível abrir o app Arquivos.")) } } }
    }
}

/// Menu "Abrir com" dos arquivos.
struct OpenWithMenu: View {
    let file: FileEntry
    var body: some View {
        Menu("Abrir com", systemImage: "arrow.up.forward.app") {
            let now = Openers.shared.choice(file)
            ForEach(Opener.options(file)) { o in Button(L(o.title) + (o == now ? " · " + L("padrão") : ""), systemImage: o.icon) { Explorer.shared.open(file, with: o) } }
            Divider(); Button("Escolher o padrão…", systemImage: "star") { Explorer.shared.sheet = .info(file) }
        }
    }
}
/// Padrões salvos, em Configurações.
struct OpenersPage: View {
    @ObservedObject private var o = Openers.shared
    @Environment(\.palette) private var p
    var body: some View {
        List {
            Section { ForEach(o.map.keys.sorted(), id: \.self) { k in HStack { Text(verbatim: "." + k).font(.body.monospaced().weight(.semibold)); Spacer(); if let v = o.map[k] { Label(L(v.title), systemImage: v.icon).foregroundStyle(p.dim) }; Button("Esquecer", systemImage: "xmark.circle.fill") { o.forget(k) }.labelStyle(.iconOnly).buttonStyle(.borderless) }.listRowBackground(p.surface) } }
            footer: { Text("Para definir um padrão, segure um arquivo, abra Informações e escolha em Abrir com.") }
        }.gcpForm().overlay { if o.map.isEmpty { ContentUnavailableView("Nenhum padrão definido", systemImage: "arrow.up.forward.app", description: Text("Cada tipo abre na tela sugerida pelo app.")).allowsHitTesting(false) } }.navigationTitle("Abrir com").navigationBarTitleDisplayMode(.inline)
    }
}
