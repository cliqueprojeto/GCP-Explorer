import CryptoKit
import Foundation
import Security

/// Leitura e escrita mínimas de DER, o formato dos certificados e das assinaturas.
struct DER {
    let b: [UInt8], tag: UInt8, body: Range<Int>, whole: Range<Int>
    init?(_ b: [UInt8], _ at: Int = 0) {
        guard at + 1 < b.count else { return nil }
        var i = at + 1, n = Int(b[i]); i += 1
        if n >= 0x80 { let k = n & 0x7f; guard k > 0, k <= 4, i + k <= b.count else { return nil }; n = 0; for _ in 0..<k { n = n << 8 | Int(b[i]); i += 1 } }
        guard i + n <= b.count else { return nil }
        self.b = b; tag = b[at]; body = i..<(i + n); whole = at..<(i + n)
    }
    var kids: [DER] { var o: [DER] = [], i = body.lowerBound; while i < body.upperBound, let k = DER(b, i), k.whole.upperBound <= body.upperBound { o.append(k); i = k.whole.upperBound }; return o }
    var bytes: [UInt8] { Array(b[body]) }
    var all: [UInt8] { Array(b[whole]) }
    static func make(_ tag: UInt8, _ c: [UInt8]) -> [UInt8] { let n = c.count; if n < 128 { return [tag, UInt8(n)] + c }; var l: [UInt8] = [], v = n; while v > 0 { l.insert(UInt8(v & 255), at: 0); v >>= 8 }; return [tag, 0x80 | UInt8(l.count)] + l + c }
    static func seq(_ p: [UInt8]...) -> [UInt8] { make(0x30, p.flatMap { $0 }) }
    /// SET OF em ordem canônica.
    static func set(_ p: [[UInt8]]) -> [UInt8] { make(0x31, p.sorted { $0.lexicographicallyPrecedes($1) }.flatMap { $0 }) }
    static func oid(_ s: String) -> [UInt8] { let n = s.split(separator: ".").compactMap { Int($0) }; var o = [UInt8(n[0] * 40 + n[1])]; for v in n.dropFirst(2) { var p = [UInt8(v & 127)], x = v >> 7; while x > 0 { p.insert(UInt8(x & 127) | 128, at: 0); x >>= 7 }; o += p }; return make(6, o) }
}

/// Certificado A1 (.pfx ou .p12). A senha é pedida a cada assinatura e nunca é guardada.
struct SigningKey {
    enum Failure: LocalizedError {
        case password, noKey, expired(Date), early(Date), kind, unreadable
        var errorDescription: String? {
            switch self {
            case .password: L("Senha do certificado incorreta.")
            case .noKey: L("Este arquivo não traz a chave privada. Exporte o certificado A1 completo, em .pfx ou .p12.")
            case .expired(let d): L("O certificado venceu em {0}.", d.formatted(date: .long, time: .omitted))
            case .early(let d): L("O certificado só vale a partir de {0}.", d.formatted(date: .long, time: .omitted))
            case .kind: L("O tipo de chave deste certificado não é aceito.")
            case .unreadable: L("Não foi possível ler este certificado.")
            }
        }
    }
    let key: SecKey, leaf: [UInt8], chain: [[UInt8]], name: String, issuer: String, from: Date, until: Date
    init(_ pfx: Data, password: String) throws {
        var out: CFArray?, c: SecCertificate, k: SecKey, rest: [SecCertificate]
        let s = SecPKCS12Import(pfx as CFData, [kSecImportExportPassphrase as String: password] as CFDictionary, &out)
        if s == errSecSuccess {
            guard let l = out as? [[String: Any]] else { throw Failure.unreadable }
            guard let e = l.first(where: { $0[kSecImportItemIdentity as String] != nil }), let any = e[kSecImportItemIdentity as String] else { throw Failure.noKey }
            let id = any as! SecIdentity; var pk: SecKey?, pc: SecCertificate?
            guard SecIdentityCopyPrivateKey(id, &pk) == errSecSuccess, let pk, SecIdentityCopyCertificate(id, &pc) == errSecSuccess, let pc else { throw Failure.noKey }
            c = pc; k = pk; rest = e[kSecImportItemCertChain as String] as? [SecCertificate] ?? []
        } else {
            // O sistema não abre os formatos mais novos e, às vezes, chama isso de senha errada.
            do { let r = try PKCS12.read([UInt8](pfx), password: password); c = r.leaf; k = r.key; rest = r.others } catch PKCS12.Failure.password { throw Failure.password } catch { throw s == errSecAuthFailed || s == errSecPkcs12VerifyFailure ? Failure.password : Failure.unreadable }
        }
        key = k; leaf = [UInt8](SecCertificateCopyData(c) as Data); name = (SecCertificateCopySubjectSummary(c) as String?) ?? ""
        let me = leaf; chain = [me] + rest.map { [UInt8](SecCertificateCopyData($0) as Data) }.filter { $0 != me }
        guard let i = CertInfo(me) else { throw Failure.unreadable }; issuer = i.issuerName; from = i.from; until = i.until
    }
    /// ICP‑Brasil grava “NOME:CPF” no titular; o carimbo visível leva só o nome.
    var person: String { name.replacingOccurrences(of: ":\\d+$", with: "", options: .regularExpression) }
    func check(_ now: Date = Date()) throws { if now > until { throw Failure.expired(until) }; if now < from { throw Failure.early(from) } }

    /// Assinatura CMS separada do conteúdo, no perfil PAdES básico.
    func cms(digest: [UInt8]) throws -> [UInt8] {
        guard let i = CertInfo(leaf) else { throw Failure.unreadable }
        let sha = DER.seq(DER.oid("2.16.840.1.101.3.4.2.1"), [5, 0]), data = DER.oid("1.2.840.113549.1.7.1")
        func attr(_ o: String, _ v: [UInt8]) -> [UInt8] { DER.seq(DER.oid(o), DER.make(0x31, v)) }
        let name = DER.seq(DER.make(0xA4, i.issuer))
        let attrs = [attr("1.2.840.113549.1.9.3", data), attr("1.2.840.113549.1.9.4", DER.make(4, digest)),
                     attr("1.2.840.113549.1.9.16.2.47", DER.seq(DER.seq(DER.seq(DER.make(4, Array(SHA256.hash(data: leaf))), DER.seq(name, i.serial)))))]
        let set = DER.set(attrs), type = (SecKeyCopyAttributes(key) as? [String: Any])?[kSecAttrKeyType as String] as? String
        let rsa = type == kSecAttrKeyTypeRSA as String; guard rsa || type == kSecAttrKeyTypeECSECPrimeRandom as String else { throw Failure.kind }
        var err: Unmanaged<CFError>?
        guard let s = SecKeyCreateSignature(key, rsa ? .rsaSignatureMessagePKCS1v15SHA256 : .ecdsaSignatureMessageX962SHA256, Data(set) as CFData, &err) else { throw err?.takeRetainedValue() ?? Failure.kind as Error }
        var implicit = set; implicit[0] = 0xA0
        let signer = DER.seq([2, 1, 1], DER.seq(i.issuer, i.serial), sha, implicit, rsa ? DER.seq(DER.oid("1.2.840.113549.1.1.1"), [5, 0]) : DER.seq(DER.oid("1.2.840.10045.4.3.2")), DER.make(4, [UInt8](s as Data)))
        let signed = DER.seq([2, 1, 1], DER.make(0x31, sha), DER.seq(data), DER.make(0xA0, chain.flatMap { $0 }), DER.make(0x31, signer))
        return DER.seq(DER.oid("1.2.840.113549.1.7.2"), DER.make(0xA0, signed))
    }
}
struct CertInfo {
    let serial: [UInt8], issuer: [UInt8], from: Date, until: Date, issuerName: String
    init?(_ der: [UInt8]) {
        guard let t = DER(der)?.kids.first?.kids, t.count > 5 else { return nil }
        let o = t[0].tag == 0xA0 ? 1 : 0, v = t[o + 3].kids; guard v.count == 2, let a = Self.date(v[0]), let b = Self.date(v[1]) else { return nil }
        serial = t[o].all; issuer = t[o + 2].all; from = a; until = b
        issuerName = t[o + 2].kids.flatMap(\.kids).last { $0.kids.first?.bytes == [0x55, 4, 3] }.map { String(decoding: $0.kids[1].bytes, as: UTF8.self) } ?? ""
    }
    private static func date(_ d: DER) -> Date? { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = d.tag == 0x17 ? "yyMMddHHmmss'Z'" : "yyyyMMddHHmmss'Z'"; if d.tag == 0x17 { f.twoDigitStartDate = DateComponents(calendar: .init(identifier: .gregorian), year: 1950).date }; return f.date(from: String(decoding: d.bytes, as: UTF8.self)) }
}

enum CertificateStore {
    struct Item: Codable, Identifiable, Hashable { let id: String, name: String, issuer: String, until: Date; var expired: Bool { until < Date() } }
    private static var dir: URL { let u = URL.applicationSupportDirectory.appendingPathComponent("Certificados", isDirectory: true); try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }
    static func list() -> [Item] { (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?.filter { $0.pathExtension == "json" }.compactMap { try? JSONDecoder().decode(Item.self, from: Data(contentsOf: $0)) }.sorted { $0.until > $1.until } ?? [] }
    static func add(_ data: Data, password: String) throws -> Item {
        let k = try SigningKey(data, password: password), id = SHA256.hash(data: k.leaf).prefix(12).map { String(format: "%02x", $0) }.joined(), i = Item(id: id, name: k.name, issuer: k.issuer, until: k.until)
        var u = dir.appendingPathComponent(id + ".pfx"); try data.write(to: u, options: [.atomic, .completeFileProtection])
        // Chave privada não vai para o backup do aparelho.
        var v = URLResourceValues(); v.isExcludedFromBackup = true; try? u.setResourceValues(v)
        try JSONEncoder().encode(i).write(to: dir.appendingPathComponent(id + ".json"), options: [.atomic, .completeFileProtection]); return i
    }
    static func open(_ i: Item, password: String) throws -> SigningKey { try SigningKey(Data(contentsOf: dir.appendingPathComponent(i.id + ".pfx")), password: password) }
    static func remove(_ i: Item) { for x in ["pfx", "json"] { try? FileManager.default.removeItem(at: dir.appendingPathComponent(i.id + "." + x)) } }
}
