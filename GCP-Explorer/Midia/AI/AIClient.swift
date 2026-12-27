import Foundation
import Security

enum Keychain {
    private static func query(_ k: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "gcp.fluid.keys", kSecAttrAccount as String: k]
    }
    static func get(_ k: String) -> String? {
        var q = query(k); q[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func set(_ k: String, _ v: String?) throws {
        SecItemDelete(query(k) as CFDictionary)
        guard let v, !v.isEmpty else { return }
        var q = query(k)
        q[kSecValueData as String] = Data(v.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let s = SecItemAdd(q as CFDictionary, nil)
        if s != errSecSuccess { throw NSError(domain: NSOSStatusErrorDomain, code: Int(s), userInfo: [NSLocalizedDescriptionKey: L("Não foi possível guardar a chave no Keychain ({0}).", Int(s))]) }
    }
}

struct AIProvider: Identifiable {
    let id: String, name: String, base: String, keyURL: String, free: String
    var special = false
    static let all: [AIProvider] = [
        AIProvider(id: "gemini", name: "Google Gemini", base: "https://generativelanguage.googleapis.com/v1beta", keyURL: "https://aistudio.google.com/apikey", free: "Grátis, com limite diário"),
        AIProvider(id: "groq", name: "Groq", base: "https://api.groq.com/openai/v1", keyURL: "https://console.groq.com/keys", free: "Grátis, com limite diário"),
        AIProvider(id: "openrouter", name: "OpenRouter", base: "https://openrouter.ai/api/v1", keyURL: "https://openrouter.ai/keys", free: "Tem modelos grátis"),
        AIProvider(id: "mistral", name: "Mistral", base: "https://api.mistral.ai/v1", keyURL: "https://console.mistral.ai/api-keys", free: "Teste grátis"),
        AIProvider(id: "openai", name: "OpenAI", base: "https://api.openai.com/v1", keyURL: "https://platform.openai.com/api-keys", free: ""),
        AIProvider(id: "anthropic", name: "Anthropic", base: "https://api.anthropic.com/v1", keyURL: "https://console.anthropic.com/settings/keys", free: ""),
        AIProvider(id: "xai", name: "xAI Grok", base: "https://api.x.ai/v1", keyURL: "https://console.x.ai", free: ""),
        AIProvider(id: "ollama", name: "Ollama (rede local)", base: "http://", keyURL: "https://ollama.com/download", free: "Grátis, no seu computador"),
        AIProvider(id: "removebg", name: "remove.bg", base: "https://api.remove.bg/v1.0", keyURL: "https://www.remove.bg/api", free: "Só remoção de fundo", special: true),
        AIProvider(id: "photoroom", name: "Photoroom", base: "https://sdk.photoroom.com/v1", keyURL: "https://www.photoroom.com/api", free: "Só remoção de fundo", special: true),
    ]
    static func find(_ id: String) -> AIProvider? { all.first { $0.id == id } }
    var configured: Bool { Keychain.get(id) != nil }
}

struct AIError: LocalizedError { let text: String; var errorDescription: String? { text } }

struct AIToolCall { let id: String, name: String, args: [String: Any] }
struct AIMessage {
    enum Role { case user, assistant, tool }
    let role: Role
    var text = ""
    var images: [Data] = []
    var calls: [AIToolCall] = []
    var callID = "", toolName = ""
    /// Conteúdo bruto do provedor (assinaturas de raciocínio do Gemini/Anthropic).
    var raw: [[String: Any]]?
    var rawProvider = ""
}
struct AITool { let name: String, description: String, properties: [String: Any], required: [String]
    var schema: [String: Any] { var s: [String: Any] = ["type": "object", "properties": properties]; if !required.isEmpty { s["required"] = required }; return s }
}
struct AIReply { var text = ""; var calls: [AIToolCall] = []; var raw: [[String: Any]]?; var images: [Data] = [] }

/// Provedores de IA na nuvem ou Ollama local. Só roda quando o usuário põe a própria chave.
enum AIClient {
    static func request(_ provider: String, path: String, body: [String: Any]? = nil, timeout: TimeInterval = 180) async throws -> [String: Any] {
        guard let p = AIProvider.find(provider), let key = Keychain.get(provider) else { throw AIError(text: L("Configure uma chave de IA em Configurações.")) }
        var base = p.base
        if provider == "ollama" { base = key.hasPrefix("http") ? key : "http://" + key; while base.hasSuffix("/") { base.removeLast() } }
        guard let url = URL(string: base + path) else { throw AIError(text: L("Endereço inválido.")) }
        var r = URLRequest(url: url, timeoutInterval: timeout)
        switch provider {
        case "gemini": r.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        case "anthropic": r.setValue(key, forHTTPHeaderField: "x-api-key"); r.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case "removebg": r.setValue(key, forHTTPHeaderField: "X-Api-Key")
        case "photoroom": r.setValue(key, forHTTPHeaderField: "x-api-key")
        case "ollama": break
        default: r.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        }
        if let body {
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return try await json(r)
    }
    private static func json(_ r: URLRequest) async throws -> [String: Any] {
        let (data, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200..<300).contains(code) else {
            let e = j["error"]
            let m = (e as? [String: Any])?["message"] as? String ?? e as? String ?? j["message"] as? String ?? String(data: data.prefix(200), encoding: .utf8) ?? ""
            throw AIError(text: "HTTP \(code): \(m)")
        }
        return j
    }

    // MARK: Modelos
    struct Model { let id: String; var vision: Bool? = nil; var tools: Bool? = nil }
    static func models(_ provider: String) async throws -> [Model] {
        switch provider {
        case "gemini":
            let j = try await request(provider, path: "/models?pageSize=1000", timeout: 30)
            return (j["models"] as? [[String: Any]] ?? []).filter { ($0["supportedGenerationMethods"] as? [String] ?? []).contains("generateContent") }.compactMap { ($0["name"] as? String).map { Model(id: $0.replacingOccurrences(of: "models/", with: "")) } }
        case "ollama":
            let j = try await request(provider, path: "/api/tags", timeout: 15)
            return (j["models"] as? [[String: Any]] ?? []).compactMap { ($0["name"] as? String).map { n in Model(id: n, vision: n.range(of: "llava|vision|vl|gemma3|minicpm|moondream|mistral-small3", options: .regularExpression) != nil) } }
        default:
            let j = try await request(provider, path: "/models", timeout: 30)
            return (j["data"] as? [[String: Any]] ?? []).compactMap { m in
                guard let id = m["id"] as? String else { return nil }
                let v = ((m["architecture"] as? [String: Any])?["input_modalities"] as? [String])?.contains("image")
                return Model(id: id, vision: v, tools: (m["supported_parameters"] as? [String])?.contains("tools"))
            }
        }
    }
    private static let exclude = "embed|tts|whisper|audio|realtime|transcri|moderation|dall-e|imagen|veo|search|davinci|babbage|instruct|aqa|guard|rerank|ocr|live|native|learnlm|codestral|computer|sora|deep-research|robotics|lyria|-image|image-"
    static func has(_ s: String, _ re: String) -> Bool { s.range(of: re, options: [.regularExpression, .caseInsensitive]) != nil }
    static func version(_ id: String) -> Double {
        let clean = id.lowercased().replacingOccurrences(of: "\\d{8}|\\d{4}-\\d{2}-\\d{2}|(^|[-_:.])[ae]?\\d+(\\.\\d+)?[bmk](?=$|[-_:.])", with: "", options: .regularExpression)
        var best = 0.0, rest = clean[...]
        while let r = rest.range(of: "\\d+([.-]\\d+)?", options: .regularExpression) {
            if let v = Double(rest[r].replacingOccurrences(of: "-", with: ".")), v < 100 { best = max(best, v) }
            rest = rest[r.upperBound...]
        }
        return best
    }
    /// 3: mais capaz · 2: equilibrado · 1 e 0: rápido.
    static func tier(_ s: String) -> Double {
        if has(s, "opus|ultra|(^|-)pro(-|$)|large|grok-4(?!.*fast)|gpt-5(?!.*(mini|nano))|o3(?!-mini)") { return 3 }
        if has(s, "sonnet|medium|gpt-4\\.1(?!-mini|-nano)|gpt-4o(?!-mini)|maverick") { return 2 }
        if has(s, "flash(?!-lite)|haiku|mini|small|scout|fast") { return 1 }
        return has(s, "nano|lite|tiny") ? 0 : 1.5
    }
    /// Melhor primeiro: versão mais nova e categoria, como no desktop (rankModels).
    static func rank(_ provider: String, _ list: [Model]) -> [String] {
        func score(_ m: Model) -> Double {
            var s = version(m.id) * 10 + tier(m.id) * 6
            if has(m.id, "preview|exp|beta") { s -= 2 }
            if m.id.hasSuffix("latest") { s += 1 }
            if m.id.hasSuffix(":free") { s -= 8 }
            if provider == "gemini", has(m.id, "gemma") { s -= 25 }
            return s
        }
        return list.filter { !has($0.id, exclude) && $0.tools != false }.sorted { score($0) > score($1) }.map(\.id)
    }

    // MARK: Conversa com ferramentas
    static func chat(provider: String, model: String, system: String, messages: [AIMessage], tools: [AITool] = [], maxTokens: Int = 4096) async throws -> AIReply {
        switch provider {
        case "gemini": return try await gemini(model, system, messages, tools, maxTokens)
        case "anthropic": return try await anthropic(model, system, messages, tools, maxTokens)
        default: return try await openAI(provider, model, system, messages, tools, maxTokens)
        }
    }

    private static func gemini(_ model: String, _ system: String, _ messages: [AIMessage], _ tools: [AITool], _ max: Int, extra: [String: Any] = [:]) async throws -> AIReply {
        var contents: [(String, [[String: Any]])] = []
        func push(_ role: String, _ parts: [[String: Any]]) { if contents.last?.0 == role { contents[contents.count - 1].1 += parts } else { contents.append((role, parts)) } }
        func img(_ d: Data) -> [String: Any] { ["inlineData": ["mimeType": "image/jpeg", "data": d.base64EncodedString()]] }
        for m in messages {
            switch m.role {
            case .user: push("user", [["text": m.text]] + m.images.map(img))
            case .assistant:
                if let raw = m.raw, m.rawProvider == "gemini" { push("model", raw) } else {
                    push("model", (m.text.isEmpty ? [] : [["text": m.text]]) + m.calls.map { ["functionCall": ["name": $0.name, "args": $0.args]] })
                }
            case .tool: push("user", [["functionResponse": ["name": m.toolName, "response": ["result": m.text]]]] + m.images.map(img))
            }
        }
        var gen: [String: Any] = ["maxOutputTokens": Swift.max(max, 2048)]
        gen.merge(extra) { _, b in b }
        var body: [String: Any] = ["contents": contents.map { ["role": $0.0, "parts": $0.1] }, "generationConfig": gen]
        if !system.isEmpty { body["systemInstruction"] = ["parts": [["text": system]]] }
        if !tools.isEmpty { body["tools"] = [["functionDeclarations": tools.map { t -> [String: Any] in
            var d: [String: Any] = ["name": t.name, "description": t.description]
            if !t.properties.isEmpty { d["parameters"] = t.schema }
            return d
        }]] }
        let j = try await request("gemini", path: "/models/\(model):generateContent", body: body)
        let parts = (((j["candidates"] as? [[String: Any]])?.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]]) ?? []
        if parts.isEmpty, let b = (j["promptFeedback"] as? [String: Any])?["blockReason"] as? String { throw AIError(text: L("Pedido bloqueado pelo provedor: {0}", b)) }
        var r = AIReply(raw: parts)
        for (n, p) in parts.enumerated() {
            if let t = p["text"] as? String, p["thought"] as? Bool != true { r.text += t }
            if let c = p["functionCall"] as? [String: Any], let name = c["name"] as? String { r.calls.append(AIToolCall(id: "g\(n)-\(UUID().uuidString.prefix(6))", name: name, args: c["args"] as? [String: Any] ?? [:])) }
            if let d = (p["inlineData"] as? [String: Any])?["data"] as? String, let data = Data(base64Encoded: d) { r.images.append(data) }
        }
        return r
    }

    private static func anthropic(_ model: String, _ system: String, _ messages: [AIMessage], _ tools: [AITool], _ max: Int) async throws -> AIReply {
        var msgs: [(String, [[String: Any]])] = []
        func push(_ role: String, _ b: [[String: Any]]) { if msgs.last?.0 == role { msgs[msgs.count - 1].1 += b } else { msgs.append((role, b)) } }
        func img(_ d: Data) -> [String: Any] { ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": d.base64EncodedString()]] }
        for m in messages {
            switch m.role {
            case .user: push("user", m.images.map(img) + [["type": "text", "text": m.text]])
            case .assistant:
                if let raw = m.raw, m.rawProvider == "anthropic" { push("assistant", raw) } else {
                    push("assistant", (m.text.isEmpty ? [] : [["type": "text", "text": m.text]]) + m.calls.map { ["type": "tool_use", "id": $0.id, "name": $0.name, "input": $0.args] })
                }
            case .tool: push("user", [["type": "tool_result", "tool_use_id": m.callID, "content": [["type": "text", "text": m.text]] + m.images.map(img)]])
            }
        }
        var body: [String: Any] = ["model": model, "system": system, "max_tokens": max, "messages": msgs.map { ["role": $0.0, "content": $0.1] }]
        if !tools.isEmpty { body["tools"] = tools.map { ["name": $0.name, "description": $0.description, "input_schema": $0.schema] } }
        let j = try await request("anthropic", path: "/messages", body: body)
        let content = j["content"] as? [[String: Any]] ?? []
        var r = AIReply(raw: content)
        for b in content {
            if b["type"] as? String == "text" { r.text += b["text"] as? String ?? "" }
            if b["type"] as? String == "tool_use", let id = b["id"] as? String, let n = b["name"] as? String { r.calls.append(AIToolCall(id: id, name: n, args: b["input"] as? [String: Any] ?? [:])) }
        }
        return r
    }

    private static func openAI(_ provider: String, _ model: String, _ system: String, _ messages: [AIMessage], _ tools: [AITool], _ max: Int) async throws -> AIReply {
        var msgs: [[String: Any]] = [["role": "system", "content": system]]
        var pending: [Data] = []
        func img(_ d: Data) -> [String: Any] { ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + d.base64EncodedString()]] }
        func flush() { if !pending.isEmpty { msgs.append(["role": "user", "content": [["type": "text", "text": "Images from the tools:"]] + pending.map(img)]); pending = [] } }
        for m in messages {
            if m.role != .tool { flush() }
            switch m.role {
            case .user:
                if m.images.isEmpty { msgs.append(["role": "user", "content": m.text]) } else { msgs.append(["role": "user", "content": [["type": "text", "text": m.text]] + m.images.map(img)]) }
            case .assistant:
                var a: [String: Any] = ["role": "assistant", "content": m.text]
                if !m.calls.isEmpty {
                    a["tool_calls"] = m.calls.map { c -> [String: Any] in
                        let args = (try? JSONSerialization.data(withJSONObject: c.args)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                        return ["id": c.id, "type": "function", "function": ["name": c.name, "arguments": args]]
                    }
                }
                msgs.append(a)
            case .tool: msgs.append(["role": "tool", "tool_call_id": m.callID, "content": m.text]); pending += m.images
            }
        }
        flush()
        var body: [String: Any] = ["model": model, "messages": msgs]
        body[provider == "openai" ? "max_completion_tokens" : "max_tokens"] = max
        if !tools.isEmpty { body["tools"] = tools.map { ["type": "function", "function": ["name": $0.name, "description": $0.description, "parameters": $0.schema]] } }
        let j = try await request(provider, path: provider == "ollama" ? "/v1/chat/completions" : "/chat/completions", body: body)
        let msg = (j["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any] ?? [:]
        var r = AIReply(text: msg["content"] as? String ?? "")
        for c in msg["tool_calls"] as? [[String: Any]] ?? [] {
            guard let f = c["function"] as? [String: Any], let n = f["name"] as? String else { continue }
            let args = (f["arguments"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
            r.calls.append(AIToolCall(id: c["id"] as? String ?? UUID().uuidString, name: n, args: args))
        }
        return r
    }

    // MARK: Imagem
    /// Edição generativa da foto inteira (Gemini imagem ou OpenAI gpt-image).
    static func editImage(_ jpeg: Data, prompt: String) async throws -> Data {
        if AIProvider.find("gemini")?.configured == true {
            let list = try await models("gemini").map(\.id).filter { has($0, "image") && !has($0, "imagen") }
            if let m = list.sorted(by: { version($0) > version($1) }).first {
                let r = try await gemini(m, "", [AIMessage(role: .user, text: prompt, images: [jpeg])], [], 4096, extra: ["responseModalities": ["TEXT", "IMAGE"]])
                if let i = r.images.first { return i }
                throw AIError(text: r.text.isEmpty ? L("O modelo não devolveu uma imagem.") : r.text)
            }
        }
        if let key = Keychain.get("openai") {
            let list = try await models("openai").map(\.id).filter { $0.hasPrefix("gpt-image") }.sorted { version($0) > version($1) }
            guard let m = list.first, let url = URL(string: "https://api.openai.com/v1/images/edits") else { throw AIError(text: L("Esta chave não tem um modelo de edição de imagem.")) }
            var r = URLRequest(url: url, timeoutInterval: 300)
            r.httpMethod = "POST"; r.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            multipart(&r, fields: ["model": m, "prompt": prompt, "size": "auto"], file: ("image", "image.jpg", "image/jpeg", jpeg))
            let j = try await json(r)
            if let b = (j["data"] as? [[String: Any]])?.first?["b64_json"] as? String, let d = Data(base64Encoded: b) { return d }
            throw AIError(text: L("O modelo não devolveu uma imagem."))
        }
        throw AIError(text: L("A edição por IA precisa de uma chave Gemini ou OpenAI com modelo de imagem."))
    }
    static func removeBackground(_ jpeg: Data) async throws -> Data {
        let bg = AIProvider.find("removebg")?.configured == true
        guard let key = Keychain.get(bg ? "removebg" : "photoroom"), let url = URL(string: bg ? "https://api.remove.bg/v1.0/removebg" : "https://sdk.photoroom.com/v1/segment") else { throw AIError(text: L("Configure uma chave remove.bg ou Photoroom.")) }
        var r = URLRequest(url: url, timeoutInterval: 120)
        r.httpMethod = "POST"; r.setValue(key, forHTTPHeaderField: "x-api-key")
        multipart(&r, fields: bg ? ["size": "auto"] : [:], file: ("image_file", "image.jpg", "image/jpeg", jpeg))
        let (d, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw AIError(text: "HTTP \(code)") }
        return d
    }
    /// Groq e OpenAI: mesma API, com tempos por trecho no Whisper.
    static func whisper(_ provider: String, _ m4a: Data, _ language: String?) async throws -> [TranscriptSegment] {
        guard let key = Keychain.get(provider), let base = AIProvider.find(provider)?.base, let url = URL(string: base + "/audio/transcriptions") else { throw AIError(text: L("Configure uma chave de IA em Configurações.")) }
        var r = URLRequest(url: url, timeoutInterval: 600)
        r.httpMethod = "POST"; r.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        var f = ["model": provider == "groq" ? "whisper-large-v3-turbo" : "whisper-1", "response_format": "verbose_json"]
        if let language { f["language"] = language }
        multipart(&r, fields: f, file: ("file", "fala.m4a", "audio/mp4", m4a))
        return segments(try await json(r)["segments"])
    }
    static func geminiTranscribe(_ m4a: Data, _ language: String?) async throws -> [TranscriptSegment] {
        let list = rank("gemini", try await models("gemini"))
        guard let model = list.first else { throw AIError(text: L("Nenhum modelo compatível nesta conta.")) }
        let ask = "Transcribe the speech\(language.map { " in language " + $0 } ?? "") word for word. Return a JSON array of objects {\"start\": seconds, \"end\": seconds, \"text\": string}, one per sentence. Return [] when there is no speech."
        let body: [String: Any] = ["contents": [["role": "user", "parts": [["text": ask], ["inlineData": ["mimeType": "audio/mp4", "data": m4a.base64EncodedString()]]]]],
                                   "generationConfig": ["responseMimeType": "application/json", "maxOutputTokens": 65536]]
        let j = try await request("gemini", path: "/models/\(model):generateContent", body: body, timeout: 600)
        let parts = ((j["candidates"] as? [[String: Any]])?.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
        let text = parts.filter { $0["thought"] as? Bool != true }.compactMap { $0["text"] as? String }.joined()
        guard let list = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else { throw AIError(text: L("A resposta do serviço de IA veio incompleta. Tente um trecho menor.")) }
        return segments(list)
    }
    static func segments(_ v: Any?) -> [TranscriptSegment] {
        (v as? [[String: Any]] ?? []).compactMap { s in
            guard let t = (s["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            let a = (s["start"] as? NSNumber)?.doubleValue ?? 0
            return TranscriptSegment(start: a, end: max(a, (s["end"] as? NSNumber)?.doubleValue ?? a), text: t)
        }
    }
    private static func multipart(_ r: inout URLRequest, fields: [String: String], file: (String, String, String, Data)) {
        let b = "gcp-" + UUID().uuidString
        var d = Data()
        for (k, v) in fields { d.append(Data("--\(b)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(v)\r\n".utf8)) }
        d.append(Data("--\(b)\r\nContent-Disposition: form-data; name=\"\(file.0)\"; filename=\"\(file.1)\"\r\nContent-Type: \(file.2)\r\n\r\n".utf8))
        d.append(file.3); d.append(Data("\r\n--\(b)--\r\n".utf8))
        r.setValue("multipart/form-data; boundary=\(b)", forHTTPHeaderField: "Content-Type")
        r.httpBody = d
    }
}
