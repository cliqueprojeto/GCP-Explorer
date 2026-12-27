import Foundation

/// Pedidos HTTP das nuvens: progresso, novas tentativas e mensagens de erro legíveis.
enum CloudHTTP {
    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 60; c.timeoutIntervalForResource = 24 * 3600
        c.waitsForConnectivity = false; c.httpShouldSetCookies = false; c.urlCache = nil
        return URLSession(configuration: c)
    }()

    static func data(_ r: URLRequest, delegate: URLSessionTaskDelegate? = nil, ok: Set<Int> = Set(200..<300)) async throws -> (Data, HTTPURLResponse) {
        var wait = 1.0
        for attempt in 0... {
            let (d, resp) = try await session.data(for: r, delegate: delegate)
            guard let h = resp as? HTTPURLResponse else { throw FileFailure.server(0, "") }
            if ok.contains(h.statusCode) { return (d, h) }
            // Limite de uso ou instabilidade: espera e tenta de novo.
            if attempt < 3, h.statusCode == 429 || (500..<600).contains(h.statusCode) && h.statusCode != 501 && h.statusCode != 507 || h.statusCode == 403 && String(decoding: d, as: UTF8.self).contains("ateLimitExceeded") {
                let s = h.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? wait
                try await Task.sleep(for: .seconds(min(20, s))); wait *= 2; continue
            }
            throw failure(h.statusCode, d)
        }
        throw FileFailure.server(0, "")
    }
    static func json(_ r: URLRequest) async throws -> [String: Any] {
        let (d, _) = try await data(r)
        return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
    }
    static func download(_ r: URLRequest, to target: URL, auth: ChallengeAnswer? = nil, progress: @escaping ProgressReport) async throws {
        let (tmp, resp) = try await session.download(for: r, delegate: TaskWatcher(progress, auth))
        defer { try? FileManager.default.removeItem(at: tmp) }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw failure(code, (try? Data(contentsOf: tmp, options: .mappedIfSafe).prefix(4096)).map { Data($0) } ?? Data()) }
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: tmp, to: target)
        progress(1)
    }
    @discardableResult
    static func upload(_ r: URLRequest, file: URL, auth: ChallengeAnswer? = nil, progress: @escaping ProgressReport) async throws -> Data {
        let (d, resp) = try await session.upload(for: r, fromFile: file, delegate: TaskWatcher(progress, auth))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw failure(code, d) }
        progress(1); return d
    }

    static func failure(_ code: Int, _ d: Data) -> FileFailure {
        var m = ""
        if let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            if let e = j["error"] as? [String: Any] { m = e["message"] as? String ?? "" }
            else { m = j["error_description"] as? String ?? j["error_summary"] as? String ?? j["error"] as? String ?? "" }
        } else if d.count < 200, let s = String(data: d, encoding: .utf8), !s.contains("<") { m = s }
        return .server(code, m)
    }
    static func form(_ v: [String: String]) -> Data {
        var ok = CharacterSet.alphanumerics; ok.insert(charactersIn: "-._~")
        return Data(v.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: ok) ?? "")" }.joined(separator: "&").utf8)
    }
}

/// Responde só ao servidor da conta: a senha não vai para outro endereço em redirecionamentos.
struct ChallengeAnswer: Sendable { let host: String, user: String, password: String }

final class TaskWatcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: ProgressReport, auth: ChallengeAnswer?
    private var watch: NSKeyValueObservation?
    init(_ report: @escaping ProgressReport, _ auth: ChallengeAnswer? = nil) { self.report = report; self.auth = auth }
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        watch = task.progress.observe(\.fractionCompleted) { [report] p, _ in report(p.fractionCompleted) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive c: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let kind = c.protectionSpace.authenticationMethod
        guard [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest].contains(kind) else { return (.performDefaultHandling, nil) }
        guard let auth, c.previousFailureCount == 0, c.protectionSpace.host == auth.host else { return (.rejectProtectionSpace, nil) }
        return (.useCredential, URLCredential(user: auth.user, password: auth.password, persistence: .forSession))
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        guard request.url?.host != task.originalRequest?.url?.host else { return request }
        var r = request; r.setValue(nil, forHTTPHeaderField: "Authorization"); return r
    }
}
