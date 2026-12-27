import SwiftUI

/// Transcrição e resumo pela chave de IA da pessoa (Groq, OpenAI ou Gemini). Sem chave, tudo fica no aparelho.
enum AIAudio {
    static var provider: String? { ["groq", "openai", "gemini"].first { AIProvider.find($0)?.configured == true } }
    /// Chamar ao abrir o app e quando as chaves mudarem.
    static func install() {
        AudioTranscriber.cloud = provider == nil ? nil : { url, language, progress in try await transcribe(url, language, progress) }
        let ready = !(UserDefaults.standard.string(forKey: "ai.model") ?? "").isEmpty
        AudioTranscriber.summarizer = ready ? { try await summarize($0) } : nil
    }

    private static func summarize(_ text: String) async throws -> String {
        let d = UserDefaults.standard
        let r = try await AIClient.chat(provider: d.string(forKey: "ai.provider") ?? "", model: d.string(forKey: "ai.model") ?? "",
                                        system: L("Resuma a transcrição em poucas linhas e depois liste as tarefas e combinados, se houver. Use só o que está no texto."),
                                        messages: [AIMessage(role: .user, text: text)])
        return r.text
    }

    private static func transcribe(_ url: URL, _ language: String?, _ progress: @escaping @Sendable (Double) -> Void) async throws -> [TranscriptSegment] {
        guard let provider else { throw AIError(text: L("Configure uma chave de IA em Configurações.")) }
        let dir = URL.temporaryDirectory.appendingPathComponent("ia-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("fala.m4a")
        try await AudioEncode.convert(url, to: file, format: .m4a, options: .init(kbps: 64, mono: true)) { progress($0 * 0.3) }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        guard data.count < 24_000_000 else { throw AIError(text: L("Áudio longo demais para o serviço de IA. Use a transcrição do aparelho.")) }
        progress(0.35)
        let out = provider == "gemini" ? try await AIClient.geminiTranscribe(data, language) : try await AIClient.whisper(provider, data, language)
        progress(1)
        guard !out.isEmpty else { throw AIError(text: L("Nenhuma fala reconhecida.")) }
        return out
    }
}

/// Edição generativa e recorte na nuvem dentro do editor. O resultado vira uma cópia na biblioteca.
struct CloudPhotoPanel: View {
    @ObservedObject var session: EditorSession
    @State private var prompt = ""
    @Environment(\.palette) private var palette
    private var cutter: Bool { AIProvider.find("removebg")?.configured == true || AIProvider.find("photoroom")?.configured == true }
    private var editor: Bool { AIProvider.find("gemini")?.configured == true || AIProvider.find("openai")?.configured == true }
    var body: some View {
        PanelSection("Com IA na nuvem", open: false) {
            Text("A foto vai para o provedor da sua chave. O resultado entra na biblioteca como cópia.").font(.footnote).foregroundStyle(palette.dim)
            TextField("Ex.: troque o céu por um pôr do sol", text: $prompt, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...4)
            Button("Editar com IA", systemImage: "sparkles") {
                let p = prompt
                run("Editando com IA…", png: false) { try await AIClient.editImage($0, prompt: p) }
            }.buttonStyle(.gcpPrimary).disabled(!editor || prompt.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Recortar o fundo na nuvem", systemImage: "scissors") { run("Recortando…", png: true) { try await AIClient.removeBackground($0) } }.buttonStyle(.gcp).disabled(!cutter)
            if !editor || !cutter { Text("Editar usa uma chave Gemini ou OpenAI; recortar usa remove.bg ou Photoroom. Configure em IA e modelos.").font(.footnote).foregroundStyle(palette.dim) }
        }
    }
    private func run(_ title: String, png: Bool, _ job: @escaping (Data) async throws -> Data) {
        guard let item = session.doc.item else { return }
        let library = session.library, state = session.doc.state
        Busy.shared.run(title) {
            let img = try await PhotoRenderer.render(state, source: library.file(for: item), maxPixel: 2048)
            guard let jpeg = UIImage(cgImage: img).jpegData(compressionQuality: 0.9) else { throw MediaFailure.noExport }
            let data = try await job(jpeg)
            guard UIImage(data: data) != nil else { throw MediaFailure.noImage }
            let isPNG = png || data.starts(with: [0x89, 0x50, 0x4E, 0x47]), ext = isPNG ? "png" : "jpg"
            let u = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
            try data.write(to: u); defer { try? FileManager.default.removeItem(at: u) }
            _ = try library.addExport(u, name: (item.originalName as NSString).deletingPathExtension + "-ia." + ext, from: item)
            Busy.shared.say(L("Cópia salva na biblioteca"))
        }
    }
}
