import AVFoundation
import Speech
#if canImport(FoundationModels)
import FoundationModels
#endif

struct TranscriptSegment: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var start: Double
    var end: Double
    var text: String
}

/// Transcrição com o framework Speech: no aparelho quando o idioma permite, em partes curtas cortadas em pausas.
enum AudioTranscriber {
    typealias Progress = @Sendable (Double) -> Void
    /// Serviço de IA opcional, ligado pelo assistente: (arquivo m4a, idioma "pt"… ou nil, progresso).
    nonisolated(unsafe) static var cloud: ((URL, String?, @escaping Progress) async throws -> [TranscriptSegment])?
    /// Resumo por IA opcional, ligado pelo assistente.
    nonisolated(unsafe) static var summarizer: ((String) async throws -> String)?

    static let languages: [(code: String, locale: String, name: String)] = [
        ("pt", "pt-BR", "Português"), ("en", "en-US", "English"), ("es", "es-ES", "Español"), ("fr", "fr-FR", "Français"), ("it", "it-IT", "Italiano"), ("de", "de-DE", "Deutsch")
    ]

    static func authorize() async throws {
        let s = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        guard s == .authorized else { throw AudioStudioError.denied(L("Sem acesso ao reconhecimento de fala. Libere em Ajustes › Privacidade e Segurança › Reconhecimento de Fala.")) }
    }

    /// `locale` nil = detecta entre português, inglês e espanhol pelos primeiros segundos.
    static func transcribe(url: URL, locale: Locale? = nil, progress: Progress? = nil) async throws -> [TranscriptSegment] {
        try await authorize()
        let dir = URL.temporaryDirectory.appendingPathComponent("fala-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let raw = dir.appendingPathComponent("fala.gcpraw")
        let cuts = try await audioDetached { () -> [Range<Int>] in
            let src = AudioMixReader(try await AudioDecode.open(url), channels: 1)
            try AudioRawWriter.write(try AudioResampleReader.ifNeeded(src, 16000), to: raw) { progress?($0 * 0.1) }
            return Self.chunks(try AudioRawFile(raw))
        }
        guard !cuts.isEmpty else { return [] }
        let chosen: Locale
        if let locale { chosen = locale } else { chosen = try await detect(raw, cuts[0], dir) }
        var out: [TranscriptSegment] = []
        for (i, r) in cuts.enumerated() {
            try Task.checkCancellation()
            let words = try await recognize(try part(raw, r, dir, "\(i)"), chosen)
            out += group(words, offset: Double(r.lowerBound) / 16000, limit: Double(r.upperBound) / 16000)
            progress?(0.1 + 0.9 * Double(i + 1) / Double(cuts.count))
        }
        return out
    }

    /// Partes de até 50 s, cortadas no ponto mais silencioso dos últimos 15 s.
    static func chunks(_ f: AudioRawFile, limit: Double = 50, search: Double = 15) -> [Range<Int>] {
        let rate = f.sampleRate, win = Int(rate * 0.1)
        var out: [Range<Int>] = [], p = 0
        while f.frames - p > Int(limit * rate) {
            let from = p + Int((limit - search) * rate), n = Int(search * rate), x = f.read(at: from, count: n)[0]
            var best = n, low = Float.infinity
            for k in stride(from: 0, to: n - win * 3, by: win) {
                var e: Float = 0
                for v in x[k..<(k + win * 3)] { e += v * v }
                if e < low { low = e; best = k + win * 3 / 2 }
            }
            out.append(p..<(from + best)); p = from + best
        }
        if f.frames - p > Int(rate * 0.2) { out.append(p..<f.frames) }
        return out
    }
    private static func part(_ raw: URL, _ r: Range<Int>, _ dir: URL, _ name: String) throws -> URL {
        let u = dir.appendingPathComponent(name + ".caf")
        try AudioEncode.system(try AudioRawFile(raw).reader(from: r.lowerBound, to: r.upperBound), to: u, format: .caf, options: AudioEncodeOptions(bits: 16), progress: nil)
        return u
    }
    private static func detect(_ raw: URL, _ first: Range<Int>, _ dir: URL) async throws -> Locale {
        let u = try part(raw, first.lowerBound..<min(first.upperBound, first.lowerBound + 16000 * 20), dir, "idioma")
        var best: (Locale, Double)?
        for id in ["pt-BR", "en-US", "es-ES"] {
            try Task.checkCancellation()
            let l = Locale(identifier: id)
            guard let w = try? await recognize(u, l), !w.isEmpty else { continue }
            let score = w.reduce(0.0) { $0 + Double($1.confidence) } / Double(w.count) * min(1, Double(w.count) / 8 + 0.5)
            if best == nil || score > (best?.1 ?? 0) { best = (l, score) }
        }
        return best?.0 ?? Locale(identifier: "pt-BR")
    }

    struct Word: Sendable { var start: Double, end: Double, text: String, confidence: Float }

    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var task: SFSpeechRecognitionTask?, done = false, cancelled = false
        var committed: [Word] = [], current: [Word] = []
    }
    private static func recognize(_ url: URL, _ locale: Locale) async throws -> [Word] {
        guard let r = SFSpeechRecognizer(locale: locale) else { throw AudioStudioError.message(L("Transcrição indisponível neste idioma.")) }
        guard r.isAvailable || r.supportsOnDeviceRecognition else { throw AudioStudioError.message(L("O reconhecimento de fala está indisponível agora. Verifique a internet e tente de novo.")) }
        let q = SFSpeechURLRecognitionRequest(url: url)
        q.requiresOnDeviceRecognition = r.supportsOnDeviceRecognition
        q.addsPunctuation = true; q.taskHint = .dictation; q.shouldReportPartialResults = true
        let box = Box()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<[Word], Error>) in
                let t = r.recognitionTask(with: q) { result, error in
                    box.lock.lock(); defer { box.lock.unlock() }
                    guard !box.done else { return }
                    if let result {
                        let w = result.bestTranscription.segments.map { Word(start: $0.timestamp, end: $0.timestamp + $0.duration, text: $0.substring, confidence: $0.confidence) }
                        // No aparelho, uma pausa encerra a frase e o texto recomeça: guarda o que já ficou pronto.
                        if result.isFinal || result.speechRecognitionMetadata != nil {
                            if let a = w.first?.start, let z = box.committed.last?.end, a < z - 0.05 { box.committed.removeAll { $0.end > a + 0.05 } }
                            box.committed += w; box.current = []
                        } else { box.current = w }
                        if result.isFinal { box.done = true; c.resume(returning: box.committed) }
                    } else if let error {
                        box.done = true
                        let e = error as NSError
                        if box.cancelled { c.resume(throwing: CancellationError()) }
                        else if !box.committed.isEmpty || !box.current.isEmpty { c.resume(returning: box.committed + box.current) }
                        else if e.domain == "kAFAssistantErrorDomain", [1110, 203].contains(e.code) { c.resume(returning: []) } // sem fala
                        else { c.resume(throwing: error) }
                    }
                }
                box.lock.lock(); box.task = t; let gone = box.cancelled; box.lock.unlock()
                if gone { t.cancel() }
                _ = r // mantém o reconhecedor vivo
            }
        } onCancel: {
            box.lock.lock(); box.cancelled = true; let t = box.task; box.lock.unlock(); t?.cancel()
        }
    }

    /// Junta palavras em frases: pausa ≥ 0,6 s, pontuação final ou ~90 caracteres.
    static func group(_ words: [Word], offset: Double, limit: Double) -> [TranscriptSegment] {
        var out: [TranscriptSegment] = []
        for w in words where !w.text.isEmpty {
            let s = offset + w.start, e = min(limit, max(s + 0.05, offset + w.end))
            if let l = out.last, s - l.end < 0.6, l.text.count + w.text.count < 90, !(l.text.last.map { ".?!…".contains($0) } ?? false) {
                out[out.count - 1].text += " " + w.text; out[out.count - 1].end = e
            } else { out.append(TranscriptSegment(start: s, end: e, text: w.text)) }
        }
        return out
    }

    // MARK: Texto

    static func srt(_ s: [TranscriptSegment]) -> String {
        s.enumerated().map { "\($0.offset + 1)\n\(stamp($0.element.start)) --> \(stamp($0.element.end))\n\($0.element.text)\n" }.joined(separator: "\n")
    }
    static func text(_ s: [TranscriptSegment], times: Bool) -> String {
        if times { return s.map { "[\(AudioTime.clock($0.start, cents: false))] \($0.text)" }.joined(separator: "\n") }
        var out = ""
        for (i, x) in s.enumerated() { if i > 0 { out += x.start - s[i - 1].end > 1.2 ? "\n\n" : " " }; out += x.text }
        return out
    }
    private static func stamp(_ t: Double) -> String {
        let ms = Int((max(0, t) * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000)
    }

    // MARK: Resumo

    static var canSummarize: Bool {
        if summarizer != nil { return true }
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *) { return SystemLanguageModel.default.isAvailable }
        #endif
        return false
    }
    static func summarize(_ text: String) async throws -> String {
        if let summarizer { return try await summarizer(text) }
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *) {
            let ask = L("Resuma a transcrição em poucas linhas e depois liste as tarefas e combinados, se houver. Use só o que está no texto.")
            var parts: [String] = [], rest = Substring(text)
            while !rest.isEmpty { parts.append(String(rest.prefix(6000))); rest = rest.dropFirst(6000) }
            var notes: [String] = []
            for p in parts { try Task.checkCancellation(); notes.append(try await LanguageModelSession(instructions: ask).respond(to: p).content) }
            if notes.count == 1 { return notes[0] }
            return try await LanguageModelSession(instructions: ask).respond(to: String(notes.joined(separator: "\n\n").prefix(9000))).content
        }
        #endif
        throw AudioStudioError.message(L("Configure o Assistente de IA para gerar resumos."))
    }
}
