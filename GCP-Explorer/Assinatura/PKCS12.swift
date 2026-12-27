import CommonCrypto
import CryptoKit
import Foundation
import Security

/// Leitor próprio de .pfx/.p12 para os arquivos que o iPadOS recusa: os mais novos, cifrados com AES e SHA‑256.
enum PKCS12 {
    struct Content { var key: SecKey, leaf: SecCertificate, others: [SecCertificate] }
    enum Failure: Error { case format, password }
    private static let data = DER.oid("1.2.840.113549.1.7.1"), encrypted = DER.oid("1.2.840.113549.1.7.6")

    static func read(_ b: [UInt8], password: String) throws -> Content {
        guard let top = DER(b)?.kids, top.count >= 2, let ct = top[1].kids.first, ct.all == data, let auth = top[1].kids.last?.kids.first?.bytes else { throw Failure.format }
        // O MAC diz com certeza se a senha confere.
        if top.count > 2 {
            let m = top[2].kids; guard m.count >= 2, let di = m.first?.kids, di.count == 2, let alg = di[0].kids.first?.all else { throw Failure.format }
            let rounds = m.count > 2 ? integer(m[2]) : 1, sha1 = alg == DER.oid("1.3.14.3.2.26"); guard sha1 || alg == DER.oid("2.16.840.1.101.3.4.2.1"), (1...10_000_000).contains(rounds) else { throw Failure.format }
            let k = SymmetricKey(data: derive(password, m[1].bytes, rounds, 3, sha1 ? 20 : 32, sha1: sha1)), mac: [UInt8] = sha1 ? Array(HMAC<Insecure.SHA1>.authenticationCode(for: auth, using: k)) : Array(HMAC<SHA256>.authenticationCode(for: auth, using: k))
            guard mac == di[1].bytes else { throw Failure.password }
        }
        var keys: [(der: [UInt8], id: [UInt8])] = [], certs: [(der: [UInt8], id: [UInt8])] = []
        func bags(_ c: [UInt8]) throws {
            for g in DER(c)?.kids ?? [] {
                let k = g.kids; guard k.count >= 2, let v = k[1].kids.first else { continue }
                let id = k.count > 2 ? k[2].kids.first { $0.kids.first?.all == DER.oid("1.2.840.113549.1.9.21") }?.kids.last?.kids.first?.bytes ?? [] : []
                if k[0].all == DER.oid("1.2.840.113549.1.12.10.1.1") { keys.append((v.all, id)) }
                else if k[0].all == DER.oid("1.2.840.113549.1.12.10.1.2"), v.kids.count == 2 { keys.append((try decrypt(v.kids[0], v.kids[1].bytes, password), id)) }
                else if k[0].all == DER.oid("1.2.840.113549.1.12.10.1.3"), let d = v.kids.last?.kids.first { certs.append((d.bytes, id)) }
            }
        }
        for c in DER(auth)?.kids ?? [] {
            let k = c.kids; guard k.count == 2 else { continue }
            if k[0].all == data, let o = k[1].kids.first { try bags(o.bytes) }
            else if k[0].all == encrypted, let e = k[1].kids.first?.kids.last?.kids, e.count == 3 { try bags(decrypt(e[1], e[2].tag == 0x80 ? e[2].bytes : e[2].kids.flatMap(\.bytes), password)) }
        }
        guard let k = keys.first, let key = secKey(k.der) else { throw Failure.format }
        // O titular é o certificado cuja chave pública combina com a chave privada.
        let pub = SecKeyCopyPublicKey(key).flatMap { SecKeyCopyExternalRepresentation($0, nil) as Data? }, all = certs.compactMap { SecCertificateCreateWithData(nil, Data($0.der) as CFData) }
        guard let n = all.firstIndex(where: { SecCertificateCopyKey($0).flatMap { SecKeyCopyExternalRepresentation($0, nil) as Data? } == pub && pub != nil }) else { throw Failure.format }
        return Content(key: key, leaf: all[n], others: all.enumerated().filter { $0.offset != n }.map(\.element))
    }
    private static func integer(_ d: DER) -> Int { d.bytes.count > 6 ? 0 : d.bytes.reduce(0) { $0 << 8 | Int($1) } }
    private static func secKey(_ p8: [UInt8]) -> SecKey? {
        guard let k = DER(p8)?.kids, k.count >= 3 else { return nil }
        guard k[1].kids.first?.all == DER.oid("1.2.840.113549.1.1.1") else {
            // Curva elíptica: ponto público seguido do valor privado.
            guard let e = DER(k[2].bytes)?.kids, e.count > 1, let q = e.first(where: { $0.tag == 0xA1 })?.kids.first?.bytes.dropFirst() else { return nil }
            return SecKeyCreateWithData(Data(q + e[1].bytes) as CFData, [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary, nil)
        }
        return SecKeyCreateWithData(Data(k[2].bytes) as CFData, [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary, nil)
    }
    private static func decrypt(_ alg: DER, _ c: [UInt8], _ password: String) throws -> [UInt8] {
        guard let o = alg.kids.first?.all, let p = alg.kids.last?.kids, p.count == 2 else { throw Failure.format }
        if o == DER.oid("1.2.840.113549.1.12.1.3") { let s = p[0].bytes, n = integer(p[1]); return try crypt(CCAlgorithm(kCCAlgorithm3DES), derive(password, s, n, 1, 24, sha1: true), derive(password, s, n, 2, 8, sha1: true), c) }
        if o == DER.oid("1.2.840.113549.1.12.1.6") { let s = p[0].bytes, n = integer(p[1]); return try crypt(CCAlgorithm(kCCAlgorithmRC2), derive(password, s, n, 1, 5, sha1: true), derive(password, s, n, 2, 8, sha1: true), c) }
        guard o == DER.oid("1.2.840.113549.1.5.13"), let kdf = p[0].kids.last?.kids, kdf.count >= 2, p[0].kids.first?.all == DER.oid("1.2.840.113549.1.5.12"), p[1].kids.count == 2 else { throw Failure.format }
        let bits = [("2.16.840.1.101.3.4.1.2", 16), ("2.16.840.1.101.3.4.1.22", 24), ("2.16.840.1.101.3.4.1.42", 32)].first { DER.oid($0.0) == p[1].kids[0].all }?.1
        guard let n = bits else { throw Failure.format }
        let prf = kdf.last.flatMap { $0.tag == 0x30 ? $0.kids.first?.all : nil }, sha: Int = prf == nil || prf == DER.oid("1.2.840.113549.2.7") ? kCCPRFHmacAlgSHA1 : prf == DER.oid("1.2.840.113549.2.9") ? kCCPRFHmacAlgSHA256 : -1; guard sha >= 0 else { throw Failure.format }
        let salt = kdf[0].bytes, pw = Array(password.utf8CString), rounds = integer(kdf[1]); guard (1...10_000_000).contains(rounds) else { throw Failure.format }; var k = [UInt8](repeating: 0, count: n)
        guard CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw, pw.count - 1, salt, salt.count, CCPseudoRandomAlgorithm(sha), UInt32(rounds), &k, n) == kCCSuccess else { throw Failure.format }
        return try crypt(CCAlgorithm(kCCAlgorithmAES), k, p[1].kids[1].bytes, c)
    }
    private static func crypt(_ a: CCAlgorithm, _ k: [UInt8], _ iv: [UInt8], _ c: [UInt8]) throws -> [UInt8] {
        guard iv.count == (a == CCAlgorithm(kCCAlgorithmAES) ? 16 : 8) else { throw Failure.format }
        var o = [UInt8](repeating: 0, count: c.count + 32), n = 0; let room = o.count
        guard CCCrypt(CCOperation(kCCDecrypt), a, CCOptions(kCCOptionPKCS7Padding), k, k.count, iv, c, c.count, &o, room, &n) == kCCSuccess else { throw Failure.password }; return Array(o[0..<n])
    }
    /// Derivação de chave do PKCS#12 (RFC 7292, apêndice B).
    private static func derive(_ pw: String, _ salt: [UInt8], _ rounds: Int, _ id: UInt8, _ need: Int, sha1: Bool) -> [UInt8] {
        let v = 64; var p: [UInt8] = []; for u in pw.utf16 { p += [UInt8(u >> 8), UInt8(u & 255)] }; p += [0, 0]
        func fill(_ s: [UInt8]) -> [UInt8] { s.isEmpty ? [] : (0..<(v * ((s.count + v - 1) / v))).map { s[$0 % s.count] } }
        func hash(_ x: [UInt8]) -> [UInt8] { sha1 ? Array(Insecure.SHA1.hash(data: x)) : Array(SHA256.hash(data: x)) }
        var i = fill(salt) + fill(p), out: [UInt8] = []; let d = [UInt8](repeating: id, count: v)
        while out.count < need {
            var a = hash(d + i); for _ in 1..<max(1, rounds) { a = hash(a) }; out += a; let b = (0..<v).map { a[$0 % a.count] }
            for j in stride(from: 0, to: i.count, by: v) { var c = 1; for k in stride(from: v - 1, through: 0, by: -1) { c += Int(i[j + k]) + Int(b[k]); i[j + k] = UInt8(c & 255); c >>= 8 } }
        }
        return Array(out[0..<need])
    }
}
