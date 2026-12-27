import AppIntents
import PDFKit
import UIKit
import UniformTypeIdentifiers

/// Ações para o app Atalhos. Ligando "Mostrar na Folha de Compartilhamento" em um atalho,
/// elas rodam a partir de qualquer app, sem abrir o GCP Explorer.
enum IntentWork {
    struct Failure: Error, CustomLocalizedStringResourceConvertible { let text: String; var localizedStringResource: LocalizedStringResource { "\(text)" } }
    /// Copia os arquivos recebidos para uma pasta temporária e devolve o resultado pronto.
    static func run(_ files: [IntentFile], _ f: ([URL], URL) async throws -> [URL]) async throws -> [IntentFile] {
        do {
            let dir = try TempFolder.make(), sub = dir.appendingPathComponent("in", isDirectory: true), out = dir.appendingPathComponent("out", isDirectory: true); defer { try? FileManager.default.removeItem(at: dir) }
            for d in [sub, out] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
            var l: [URL] = []; for i in files { let u = sub.appendingPathComponent(FileNames.free(FileNames.safe(i.filename), taken: Set(l.map(\.lastPathComponent)))); try i.data.write(to: u); l.append(u) }
            guard !l.isEmpty else { throw Failure(text: L("Nenhum arquivo recebido.")) }
            return try await f(l, out).map { IntentFile(data: try Data(contentsOf: $0), filename: $0.lastPathComponent, type: UTType(filenameExtension: $0.pathExtension)) }
        } catch let e as Failure { throw e } catch { throw Failure(text: error.localizedDescription) }
    }
    static func pdf(_ t: PDFTool, _ files: [IntentFile]) async throws -> [IntentFile] { try await run(files) { try await PDFEngine.run(t, $0, PDFOptions(), in: $1) { _ in } } }
}
struct CompressPDFIntent: AppIntent {
    static var title: LocalizedStringResource = "Compactar PDF"
    static var description = IntentDescription("Reduz o tamanho de PDFs com fotos e digitalizações.")
    @Parameter(title: "PDFs", supportedTypeIdentifiers: ["com.adobe.pdf"]) var files: [IntentFile]
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> { .result(value: try await IntentWork.pdf(.compress, files)) }
}
struct MergePDFIntent: AppIntent {
    static var title: LocalizedStringResource = "Juntar PDFs"
    static var description = IntentDescription("Une vários PDFs em um só.")
    @Parameter(title: "PDFs", supportedTypeIdentifiers: ["com.adobe.pdf"]) var files: [IntentFile]
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> { .result(value: try await IntentWork.pdf(.merge, files)) }
}
struct ImagesToPDFIntent: AppIntent {
    static var title: LocalizedStringResource = "Imagens para PDF"
    static var description = IntentDescription("Cria um PDF com as imagens, na ordem recebida.")
    @Parameter(title: "Imagens", supportedTypeIdentifiers: ["public.image"]) var files: [IntentFile]
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> { .result(value: try await IntentWork.pdf(.images, files)) }
}
struct ZipIntent: AppIntent {
    static var title: LocalizedStringResource = "Compactar em ZIP"
    static var description = IntentDescription("Junta os arquivos em um ZIP.")
    @Parameter(title: "Arquivos", supportedTypeIdentifiers: ["public.data"]) var files: [IntentFile]
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        .result(value: try await IntentWork.run(files) { l, d in let u = d.appendingPathComponent((l.count == 1 ? l[0].deletingPathExtension().lastPathComponent : L("Arquivos")) + ".zip"); try Archive.create(l, to: u, format: .zip); return [u] })
    }
}
struct ReadTextIntent: AppIntent {
    static var title: LocalizedStringResource = "Extrair texto"
    static var description = IntentDescription("Lê o texto de PDFs, imagens e documentos, sem internet.")
    @Parameter(title: "Arquivos", supportedTypeIdentifiers: ["public.data"]) var files: [IntentFile]
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        var t: [String] = []
        _ = try await IntentWork.run(files) { l, _ in for u in l { t.append(FileKind.of(u.pathExtension.lowercased()) == .image ? try ScanEngine.load(u, 3000).map { try PDFEngine.recognize($0).map(\.text).joined(separator: "\n") } ?? "" : try DocText.read(u)) }; return [] }
        return .result(value: t.joined(separator: "\n\n"))
    }
}
struct OpenHereIntent: AppIntent {
    static var title: LocalizedStringResource = "Abrir com o GCP Explorer"
    static var description = IntentDescription("Abre o app com as ações para estes arquivos.")
    static var openAppWhenRun = true
    @Parameter(title: "Arquivos", supportedTypeIdentifiers: ["public.data"]) var files: [IntentFile]
    @MainActor func perform() async throws -> some IntentResult {
        let d = try TempFolder.make(); for f in files { let u = d.appendingPathComponent(FileNames.safe(f.filename)); try f.data.write(to: u); Explorer.shared.arrived(u) }; return .result()
    }
}
struct ScanIntent: AppIntent {
    static var title: LocalizedStringResource = "Digitalizar documento"
    static var openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult { let e = Explorer.shared; if e.screen == nil { e.screen = .scan(e.output) }; return .result() }
}
struct NoteIntent: AppIntent {
    static var title: LocalizedStringResource = "Nova nota"
    static var openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult { if Explorer.shared.screen == nil { Explorer.shared.newNote() }; return .result() }
}
struct ExplorerShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ScanIntent(), phrases: ["Digitalizar com \(.applicationName)", "Scan with \(.applicationName)"], shortTitle: "Digitalizar", systemImageName: "doc.viewfinder")
        AppShortcut(intent: NoteIntent(), phrases: ["Nova nota no \(.applicationName)", "New note in \(.applicationName)"], shortTitle: "Nova nota", systemImageName: "square.and.pencil")
    }
}
