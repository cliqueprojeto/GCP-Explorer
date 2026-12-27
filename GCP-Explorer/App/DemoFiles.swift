#if DEBUG
import PDFKit
import SwiftUI

/// Arquivos de exemplo para testes e capturas no simulador (`-demo`). Não entra na versão distribuída.
enum DemoFiles {
    /// `-tela nome`: abre direto uma tela, para conferir o visual.
    @MainActor static func open() async {
        guard CommandLine.arguments.contains("-demo") else { return }
        let f = FileManager.default.temporaryDirectory.appending(path: "tela.txt"); try? FileManager.default.removeItem(at: f)
        if let t = UserDefaults.standard.string(forKey: "tela") { await show(t) }
        while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(300)); if let t = try? String(contentsOf: f, encoding: .utf8) { try? FileManager.default.removeItem(at: f); Explorer.shared.screen = nil; Explorer.shared.sheet = nil; AppState.shared.tool = nil; AppState.shared.viewing = nil; AppState.shared.showPlayer = false; await show(t.trimmingCharacters(in: .whitespacesAndNewlines)) } }
    }
    @MainActor private static func show(_ t: String) async {
        let ex = Explorer.shared, app = Places.shared.app, base = app.base
        try? await Task.sleep(for: .milliseconds(600))
        func entry(_ n: String) -> FileEntry? { app.entry(base.appending(path: n), parent: (n as NSString).deletingLastPathComponent) }
        func media(_ t: AppState.Tab) { AppState.shared.tab = t; ex.section = .media }
        switch t {
        case "arquivos": ex.dual = false; ex.active.selecting = false; ex.grid = true; ex.show(app.root)
        case "lista": ex.dual = false; ex.active.selecting = false; ex.show(app.root); ex.grid = false
        case "duplo": ex.grid = true; ex.show(app.root); ex.dual = true; ex.right.reset(FolderRef(source: app.id, path: "Fotos", name: "Fotos"))
        case "selecao": ex.show(app.root); ex.grid = true; ex.active.reload(); try? await Task.sleep(for: .seconds(1)); ex.active.selecting = true; ex.active.selection = Set(ex.active.entries.filter { $0.ext == "pdf" }.map(\.id))
        case "inicio": ex.section = .home
        case "digitalizar": ex.screen = .scan(app.root)
        case "escuro": UserDefaults.standard.set("dark", forKey: "appearance")
        case "claro": UserDefaults.standard.set("light", forKey: "appearance")
        case "pdf": ex.section = .pdf
        case "navegador": ex.section = .browser
        case "wifi": ex.section = .wifi
        case "contas": ex.section = .accounts
        case "ajustes": ex.section = .settings
        case "lixeira": ex.section = .trash
        case "transferencias": ex.section = .transfers
        case "galeria": media(.library)
        case "musicas": media(.music)
        case "filme": media(.film)
        case "ferramentas": media(.tools)
        case "editor": if let e = entry("Proposta de projeto.pdf") { ex.open(e) }
        case "texto": if let e = entry("Roteiro.txt") { ex.open(e) }
        case "imagem": if let e = entry("Cartaz.jpg") { ex.open(e) }
        case "todas": ex.section = .tools
        case "boasvindas": UserDefaults.standard.set(false, forKey: "ex.welcome")
        case "semboasvindas": UserDefaults.standard.set(true, forKey: "ex.welcome")
        case "recebido": if let e = entry("Contrato.pdf") { ex.sheet = .arrived([e]) }
        case "assistente": if let e = entry("Contrato.pdf") { ex.sheet = .assistant([e], nil) }
        case "certificado": if let e = entry("Contrato.pdf") { ex.sheet = .certificate([e]) }
        case "compactar": ex.sheet = .compress(["Contrato.pdf", "Cartaz.jpg"].compactMap(entry))
        case "ia": AppState.shared.tool = .settings
        case "foto": if let e = entry("Fotos/Palco.jpg") { ex.open(e, among: ["Fotos/Palco.jpg", "Fotos/Plateia.jpg"].compactMap(entry)) }
        case "editafoto": if let e = entry("Fotos/Palco.jpg"), let u = e.url, let i = MediaLibrary.shared.open(u, e) { AppState.shared.tool = .edit(i) }
        case "gravar": AppState.shared.tool = .audioStudio(nil)
        case "audio": if let e = entry("Tom.wav"), let u = e.url, let i = MediaLibrary.shared.open(u, e) { AppState.shared.tool = .audioStudio(i) }
        case "tocar": if let e = entry("Tom.wav") { ex.open(e) }
        case "rar": if let e = entry("Entrega.7z") { ex.open(e) }
        case "banco": if let e = entry("Contrato.pdf") { ex.editPDF(e, .sign) }
        case "csv": if let e = entry("Orçamento.csv") { ex.open(e) }
        case "juntar": ex.sheet = .pdfTool(.merge, [base.appending(path: "Contrato.pdf"), base.appending(path: "Proposta de projeto.pdf")])
        case "info": if let e = entry("Contrato.pdf") { ex.sheet = .info(e) }
        case "renomear": ex.sheet = .rename(["Contrato.pdf", "Proposta de projeto.pdf"].compactMap(entry))
        case "espaco": ex.section = .space
        case "etiquetas": ex.sheet = .tags
        case "comtags": let l = ["Contrato.pdf", "Cartaz.jpg", "Projetos", "Fotos"].compactMap(entry); if let a = l.first { Places.shared.set("red", [a], true); Places.shared.set("blue", [a], true) }; Places.shared.set("green", Array(l.dropFirst()), true); Places.shared.setLook(l.filter { $0.name == "Fotos" }, FolderLook(hex: 0xf25c9a, symbol: "camera.fill")); if let n = entry("Notas fiscais") { Places.shared.setLook([n], FolderLook(hex: 0x34c7a0, symbol: "dollarsign.circle.fill")) }; ex.dual = false; ex.grid = true; ex.show(app.root)
        case "pasta": if let e = entry("Fotos") { ex.sheet = .folderLook([e]) }
        case "editarpdf": if let e = entry("Contrato.pdf") { ex.editPDF(e, .edit) }
        case "painelia": ex.show(app.root); ex.assistant = true
        case "destino": ex.sheet = .pickFolder("Mover para") { _ in }
        default: break
        }
    }
    static func prepare() {
        guard CommandLine.arguments.contains("-demo") else { return }
        let fm = FileManager.default, d = Places.shared.app.base
        guard !fm.fileExists(atPath: d.appending(path: "Projetos").path) else { return }
        for f in ["Projetos/Roteiros", "Notas fiscais", "Fotos"] { try? fm.createDirectory(at: d.appending(path: f), withIntermediateDirectories: true) }
        func pdf(_ n: String, _ title: String, _ pages: Int) {
            let b = CGRect(x: 0, y: 0, width: 595, height: 842)
            try? UIGraphicsPDFRenderer(bounds: b).writePDF(to: d.appending(path: n)) { c in
                for i in 1...pages {
                    c.beginPage(); UIColor(red: 0.2, green: 0.25, blue: 0.6, alpha: 1).setFill(); c.fill(CGRect(x: 0, y: 0, width: 595, height: 90))
                    (title as NSString).draw(at: CGPoint(x: 48, y: 30), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 26), .foregroundColor: UIColor.white])
                    (String(repeating: "Texto de exemplo para testar busca, marcação e extração. ", count: 26) as NSString).draw(in: CGRect(x: 48, y: 130, width: 500, height: 600), withAttributes: [.font: UIFont.systemFont(ofSize: 14)])
                    ("Página \(i)" as NSString).draw(at: CGPoint(x: 48, y: 790), withAttributes: [.font: UIFont.systemFont(ofSize: 12)])
                }
            }
        }
        pdf("Proposta de projeto.pdf", "Proposta de projeto", 4); pdf("Contrato.pdf", "Contrato", 2); pdf("Notas fiscais/NF 001.pdf", "Nota de exemplo", 1)
        try? Data("Roteiro\n\n1. Abertura\n2. Entrevistas\n3. Encerramento\n".utf8).write(to: d.appending(path: "Roteiro.txt"))
        try? Data("item,valor\nCenografia,1200\nSom,800\n".utf8).write(to: d.appending(path: "Orçamento.csv"))
        for (n, c) in [("Cartaz", [UIColor.systemIndigo, .systemPink]), ("Palco", [.systemTeal, .systemBlue]), ("Plateia", [.systemOrange, .systemRed])] {
            let i = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 900)).image { x in
                CGGradient(colorsSpace: nil, colors: c.map(\.cgColor) as CFArray, locations: nil).map { x.cgContext.drawLinearGradient($0, start: .zero, end: CGPoint(x: 1200, y: 900), options: []) }
                (n as NSString).draw(at: CGPoint(x: 80, y: 700), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 110), .foregroundColor: UIColor.white])
            }
            try? i.jpegData(compressionQuality: 0.85)?.write(to: d.appending(path: n == "Cartaz" ? "Cartaz.jpg" : "Fotos/\(n).jpg"))
        }
    }
}
#endif
