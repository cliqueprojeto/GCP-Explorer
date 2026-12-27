import AuthenticationServices
import CryptoKit
import Foundation
import Network
import UIKit

enum CloudKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case google, onedrive, dropbox, webdav, ftp
    var id: Self { self }
    var name: String { switch self { case .google: "Google Drive"; case .onedrive: "OneDrive"; case .dropbox: "Dropbox"; case .webdav: "WebDAV"; case .ftp: "FTP" } }
    var icon: String { switch self { case .google: "triangle.fill"; case .onedrive: "cloud.fill"; case .dropbox: "shippingbox.fill"; case .webdav: "server.rack"; case .ftp: "arrow.up.arrow.down.square.fill" } }
    var tint: UInt32 { switch self { case .google: 0x1fa463; case .onedrive: 0x0a7bd6; case .dropbox: 0x2f6bff; case .webdav: 0x8b6cf0; case .ftp: 0xd6694a } }
}

/// Cadastro do aplicativo em cada serviço (identificador público do OAuth).
/// Vem do pacote (Config/Nuvens.local.xcconfig na compilação) ou do que a pessoa informar em Ajustes.
enum CloudClient {
    static func clientID(_ k: CloudKind) -> String { Keychain.get("nuvem.cliente." + k.rawValue) ?? built(k, "ClientID") }
    static func secret(_ k: CloudKind) -> String { Keychain.get("nuvem.cliente." + k.rawValue) != nil ? Keychain.get("nuvem.segredo." + k.rawValue) ?? "" : built(k, "ClientSecret") }
    static func ready(_ k: CloudKind) -> Bool { k == .webdav || k == .ftp || !clientID(k).isEmpty }
    static func custom(_ k: CloudKind) -> Bool { Keychain.get("nuvem.cliente." + k.rawValue) != nil }
    static func set(_ k: CloudKind, id: String, secret: String = "") throws {
        try Keychain.set("nuvem.cliente." + k.rawValue, id.trimmingCharacters(in: .whitespacesAndNewlines))
        try Keychain.set("nuvem.segredo." + k.rawValue, secret.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    private static func built(_ k: CloudKind, _ field: String) -> String {
        let v = Bundle.main.object(forInfoDictionaryKey: "GCP" + k.rawValue.capitalized + field) as? String ?? ""
        return v.hasPrefix("$(") ? "" : v
    }
    /// O mesmo arquivo "client_secret….json" que o GCP-Drive usa.
    static func importGoogle(_ file: URL) throws {
        let d = try LocalSource.read(file) { try Data(contentsOf: $0) }
        let j = try JSONSerialization.jsonObject(with: d) as? [String: Any]
        guard let c = j?["installed"] as? [String: Any], let id = c["client_id"] as? String, id.hasSuffix(".apps.googleusercontent.com") else {
            throw LoginFailure(L("Este arquivo não é um cadastro “App para computador” do Google."))
        }
        try set(.google, id: id, secret: c["client_secret"] as? String ?? "")
    }
}

struct LoginFailure: LocalizedError { let text: String; init(_ t: String) { text = t }; var errorDescription: String? { text } }

struct CloudToken: Codable, Sendable { var access: String; var refresh: String; var expires: Date }

/// Login oficial de cada serviço no navegador do sistema (OAuth 2.0 com PKCE). O app nunca vê a senha.
@MainActor
final class CloudLogin: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let s = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return s.first { $0.activationState == .foregroundActive }?.keyWindow ?? s.first?.keyWindow ?? ASPresentationAnchor()
    }

    private static func random() -> String { Data((0..<32).map { _ in UInt8.random(in: 0...255) }).urlSafe }

    func signIn(_ k: CloudKind) async throws -> CloudToken {
        let client = CloudClient.clientID(k)
        guard !client.isEmpty else { throw FileFailure.notConfigured(k.name) }
        let verifier = Self.random(), state = Self.random()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).urlSafe
        var q = ["client_id": client, "response_type": "code", "state": state, "code_challenge": challenge, "code_challenge_method": "S256"]
        var loop: LoopbackCatcher?
        let redirect: String, scheme: String, page: String
        switch k {
        case .google, .onedrive:
            let l = try await LoopbackCatcher.start(); loop = l
            redirect = "http://\(k == .google ? "127.0.0.1" : "localhost"):\(l.port)"; scheme = LoopbackCatcher.scheme
            if k == .google {
                page = "https://accounts.google.com/o/oauth2/v2/auth"
                q["scope"] = "https://www.googleapis.com/auth/drive openid email"; q["access_type"] = "offline"; q["prompt"] = "consent select_account"
            } else {
                page = "https://login.microsoftonline.com/common/oauth2/v2.0/authorize"
                q["scope"] = "Files.ReadWrite.All User.Read offline_access"; q["prompt"] = "select_account"
            }
        case .dropbox:
            scheme = "db-" + client; redirect = scheme + "://oauth2"; page = "https://www.dropbox.com/oauth2/authorize"; q["token_access_type"] = "offline"
        case .webdav, .ftp: throw FileFailure.signIn
        }
        q["redirect_uri"] = redirect
        defer { loop?.stop() }
        var c = URLComponents(string: page)!
        c.queryItems = q.map { URLQueryItem(name: $0.key, value: $0.value) }
        let back = try await open(c.url!, scheme: scheme)
        let items = URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ n: String) -> String? { items.first { $0.name == n }?.value }
        guard value("state") == state else { throw LoginFailure(L("A resposta do login não confere. Tente de novo.")) }
        if let e = value("error") { throw LoginFailure(value("error_description") ?? e) }
        guard let code = value("code") else { throw LoginFailure(L("O serviço não devolveu a autorização.")) }
        return try await Self.token(k, ["grant_type": "authorization_code", "code": code, "code_verifier": verifier, "redirect_uri": redirect], old: nil)
    }

    private func open(_ url: URL, scheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { c in
            let s = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { u, e in
                if let u { c.resume(returning: u) }
                else if (e as? ASWebAuthenticationSessionError)?.code == .canceledLogin { c.resume(throwing: CancellationError()) }
                else { c.resume(throwing: e ?? FileFailure.signIn) }
            }
            s.presentationContextProvider = self
            session = s
            if !s.start() { c.resume(throwing: LoginFailure(L("Não foi possível abrir a página de login."))) }
        }
    }

    nonisolated static func token(_ k: CloudKind, _ fields: [String: String], old: CloudToken?) async throws -> CloudToken {
        var f = fields; f["client_id"] = CloudClient.clientID(k)
        let s = CloudClient.secret(k); if !s.isEmpty { f["client_secret"] = s }
        let u: String = switch k {
        case .google: "https://oauth2.googleapis.com/token"
        case .onedrive: "https://login.microsoftonline.com/common/oauth2/v2.0/token"
        default: "https://api.dropboxapi.com/oauth2/token"
        }
        var r = URLRequest(url: URL(string: u)!); r.httpMethod = "POST"; r.httpBody = CloudHTTP.form(f)
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let (d, h) = try await CloudHTTP.data(r, ok: [200, 400, 401])
        let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        guard h.statusCode == 200, let a = j?["access_token"] as? String else {
            if old != nil { throw FileFailure.signIn }
            throw CloudHTTP.failure(h.statusCode, d)
        }
        guard let refresh = j?["refresh_token"] as? String ?? old?.refresh else { throw LoginFailure(L("O serviço não liberou o acesso permanente. Conecte de novo.")) }
        return CloudToken(access: a, refresh: refresh, expires: Date(timeIntervalSinceNow: (j?["expires_in"] as? Double ?? 3600) - 120))
    }
}

extension Data {
    var urlSafe: String { base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
}

/// Recebe a volta do login em 127.0.0.1 (exigência do Google para este tipo de cadastro) e a repassa à janela de login.
final class LoopbackCatcher: @unchecked Sendable {
    static let scheme = "gcpexplorer-login"
    private let listener: NWListener
    private(set) var port: UInt16 = 0
    private init(_ l: NWListener) { listener = l }
    static func start() async throws -> LoopbackCatcher {
        let p = NWParameters.tcp
        p.requiredInterfaceType = .loopback
        let l = try NWListener(using: p), me = LoopbackCatcher(l)
        l.newConnectionHandler = { c in
            c.start(queue: .global())
            c.receive(minimumIncompleteLength: 1, maximumLength: 16384) { d, _, _, _ in
                let line = d.map { String(decoding: $0, as: UTF8.self) }?.components(separatedBy: "\r\n").first ?? ""
                let parts = line.split(separator: " ")
                let query = parts.count > 1 ? parts[1].split(separator: "?", maxSplits: 1).dropFirst().first.map(String.init) ?? "" : ""
                let out = query.contains("state=") ? "HTTP/1.1 302 Found\r\nLocation: \(scheme)://ok?\(query)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n" : "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                c.send(content: Data(out.utf8), completion: .contentProcessed { _ in c.cancel() })
            }
        }
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            var done = false
            l.stateUpdateHandler = { s in
                guard !done else { return }
                switch s {
                case .ready: done = true; k.resume()
                case .failed(let e), .waiting(let e): done = true; k.resume(throwing: e)
                case .cancelled: done = true; k.resume(throwing: CancellationError())
                default: break
                }
            }
            l.start(queue: DispatchQueue(label: "gcp.login"))
        }
        me.port = l.port?.rawValue ?? 0
        return me
    }
    func stop() { listener.cancel() }
}

/// Guarda e renova o acesso de uma conta. Pedidos simultâneos esperam a mesma renovação.
actor TokenBox {
    let account: String, kind: CloudKind
    private var token: CloudToken?
    private var renewing: Task<CloudToken, Error>?
    init(account: String, kind: CloudKind) {
        self.account = account; self.kind = kind
        token = Keychain.get("nuvem.conta." + account).flatMap { try? JSONDecoder().decode(CloudToken.self, from: Data($0.utf8)) }
    }
    static func save(_ t: CloudToken, _ account: String) throws { try Keychain.set("nuvem.conta." + account, String(decoding: JSONEncoder().encode(t), as: UTF8.self)) }
    func access() async throws -> String {
        guard let t = token else { throw FileFailure.signIn }
        if t.expires > Date() { return t.access }
        if let r = renewing { return try await r.value.access }
        let r = Task { [kind] in try await CloudLogin.token(kind, ["grant_type": "refresh_token", "refresh_token": t.refresh], old: t) }
        renewing = r; defer { renewing = nil }
        let n = try await r.value
        token = n; try Self.save(n, account)
        return n.access
    }
}
