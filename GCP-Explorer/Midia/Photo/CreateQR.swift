import CoreGraphics
import Foundation
import UIKit

/// Gerador de QR Code (ISO/IEC 18004): modo byte UTF-8, versões 1–40, correção L/M/Q/H e máscara de menor penalidade.
struct QRMatrix {
    enum Level: Int, CaseIterable, Codable {
        case low, medium, quartile, high
        var title: String { ["Baixa (7%)", "Média (15%)", "Alta (25%)", "Máxima (30%)"][rawValue] }
    }
    enum Failure: LocalizedError { case tooLong; var errorDescription: String? { L("O conteúdo é longo demais para um QR Code.") } }
    let size: Int, version: Int
    private(set) var modules: [Bool]
    func on(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < size && y < size && modules[y * size + x] }

    private static let eccPerBlock: [[Int]] = [
        [-1, 7, 10, 15, 20, 26, 18, 20, 24, 30, 18, 20, 24, 26, 30, 22, 24, 28, 30, 28, 28, 28, 28, 30, 30, 26, 28, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30],
        [-1, 10, 16, 26, 18, 24, 16, 18, 22, 22, 26, 30, 22, 22, 24, 24, 28, 28, 26, 26, 26, 26, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28],
        [-1, 13, 22, 18, 26, 18, 24, 18, 22, 20, 24, 28, 26, 24, 20, 30, 24, 28, 28, 26, 30, 28, 30, 30, 30, 30, 28, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30],
        [-1, 17, 28, 22, 16, 22, 28, 26, 26, 24, 28, 24, 28, 22, 24, 24, 30, 28, 28, 26, 28, 30, 24, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30],
    ]
    private static let blockCount: [[Int]] = [
        [-1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 4, 4, 4, 4, 4, 6, 6, 6, 6, 7, 8, 8, 9, 9, 10, 12, 12, 12, 13, 14, 15, 16, 17, 18, 19, 19, 20, 21, 22, 24, 25],
        [-1, 1, 1, 1, 2, 2, 4, 4, 4, 5, 5, 5, 8, 9, 9, 10, 10, 11, 13, 14, 16, 17, 17, 18, 20, 21, 23, 25, 26, 28, 29, 31, 33, 35, 37, 38, 40, 43, 45, 47, 49],
        [-1, 1, 1, 2, 2, 4, 4, 6, 6, 8, 8, 8, 10, 12, 16, 12, 17, 16, 18, 21, 20, 23, 23, 25, 27, 29, 34, 34, 35, 38, 40, 43, 45, 48, 51, 53, 56, 59, 62, 65, 68],
        [-1, 1, 1, 2, 4, 4, 4, 5, 6, 8, 8, 11, 11, 16, 16, 18, 16, 19, 21, 25, 25, 25, 34, 30, 32, 35, 37, 40, 42, 45, 48, 51, 54, 57, 60, 63, 66, 70, 74, 77, 81],
    ]
    private static func rawModules(_ v: Int) -> Int {
        var r = (16 * v + 128) * v + 64
        if v >= 2 { let n = v / 7 + 2; r -= (25 * n - 10) * n - 55; if v >= 7 { r -= 36 } }
        return r
    }
    private static func dataCodewords(_ v: Int, _ e: Int) -> Int { rawModules(v) / 8 - eccPerBlock[e][v] * blockCount[e][v] }
    private static func alignment(_ v: Int) -> [Int] {
        if v == 1 { return [] }
        let n = v / 7 + 2, step = (v * 8 + n * 3 + 5) / (n * 4 - 4) * 2
        var out = [6], pos = v * 4 + 10
        while out.count < n { out.insert(pos, at: 1); pos -= step }
        return out
    }
    private static func mul(_ x: Int, _ y: Int) -> Int {
        var z = 0
        for i in stride(from: 7, through: 0, by: -1) { z = (z << 1) ^ ((z >> 7) * 0x11d); z ^= ((y >> i) & 1) * x }
        return z & 255
    }
    private static func divisor(_ n: Int) -> [Int] {
        var r = [Int](repeating: 0, count: n); r[n - 1] = 1
        var root = 1
        for _ in 0..<n {
            for j in 0..<n { r[j] = mul(r[j], root); if j + 1 < n { r[j] ^= r[j + 1] } }
            root = mul(root, 2)
        }
        return r
    }
    private static func remainder(_ data: [Int], _ div: [Int]) -> [Int] {
        var r = [Int](repeating: 0, count: div.count)
        for b in data { let f = b ^ r.removeFirst(); r.append(0); for i in div.indices { r[i] ^= mul(div[i], f) } }
        return r
    }

    init(_ text: String, level: Level = .medium) throws {
        let e = level.rawValue, bytes = Array(text.utf8)
        func countBits(_ v: Int) -> Int { v <= 9 ? 8 : 16 }
        guard let v = (1...40).first(where: { bytes.count < 1 << countBits($0) && 4 + countBits($0) + bytes.count * 8 <= Self.dataCodewords($0, e) * 8 }) else { throw Failure.tooLong }
        var bits: [Bool] = []
        func put(_ val: Int, _ len: Int) { for i in stride(from: len - 1, through: 0, by: -1) { bits.append((val >> i) & 1 == 1) } }
        put(4, 4); put(bytes.count, countBits(v))
        for b in bytes { put(Int(b), 8) }
        let cap = Self.dataCodewords(v, e) * 8
        put(0, min(4, cap - bits.count)); put(0, (8 - bits.count % 8) % 8)
        var pad = 0xec
        while bits.count < cap { put(pad, 8); pad ^= 0xec ^ 0x11 }
        let data = stride(from: 0, to: bits.count, by: 8).map { i in bits[i..<i + 8].reduce(0) { $0 << 1 | ($1 ? 1 : 0) } }

        // Blocos de correção intercalados.
        let nb = Self.blockCount[e][v], ecc = Self.eccPerBlock[e][v], raw = Self.rawModules(v) / 8, short = nb - raw % nb, len = raw / nb, div = Self.divisor(ecc)
        var blocks: [[Int]] = [], k = 0
        for i in 0..<nb {
            let n = len - ecc + (i < short ? 0 : 1)
            var d = Array(data[k..<k + n]); k += n
            let c = Self.remainder(d, div)
            if i < short { d.append(0) }
            blocks.append(d + c)
        }
        var all: [Int] = []
        for i in blocks[0].indices { for j in blocks.indices where i != len - ecc || j >= short { all.append(blocks[j][i]) } }

        let n = v * 4 + 17
        var m = [Bool](repeating: false, count: n * n), fixed = m
        func set(_ x: Int, _ y: Int, _ on: Bool) { m[y * n + x] = on; fixed[y * n + x] = true }
        for i in 0..<n { set(6, i, i % 2 == 0); set(i, 6, i % 2 == 0) }
        for (cx, cy) in [(3, 3), (n - 4, 3), (3, n - 4)] {
            for dy in -4...4 { for dx in -4...4 {
                let x = cx + dx, y = cy + dy
                if x < 0 || y < 0 || x >= n || y >= n { continue }
                let d = max(abs(dx), abs(dy)); set(x, y, d != 2 && d != 4)
            } }
        }
        let al = Self.alignment(v)
        for i in al.indices { for j in al.indices {
            if (i == 0 && j == 0) || (i == 0 && j == al.count - 1) || (i == al.count - 1 && j == 0) { continue }
            for dy in -2...2 { for dx in -2...2 { set(al[i] + dx, al[j] + dy, max(abs(dx), abs(dy)) != 1) } }
        } }
        func format(_ mask: Int) {
            let d = [1, 0, 3, 2][e] << 3 | mask
            var rem = d
            for _ in 0..<10 { rem = (rem << 1) ^ ((rem >> 9) * 0x537) }
            let fb = (d << 10 | rem) ^ 0x5412
            func bit(_ i: Int) -> Bool { (fb >> i) & 1 == 1 }
            for i in 0...5 { set(8, i, bit(i)) }
            set(8, 7, bit(6)); set(8, 8, bit(7)); set(7, 8, bit(8))
            for i in 9..<15 { set(14 - i, 8, bit(i)) }
            for i in 0..<8 { set(n - 1 - i, 8, bit(i)) }
            for i in 8..<15 { set(8, n - 15 + i, bit(i)) }
            set(8, n - 8, true)
        }
        format(0)
        if v >= 7 {
            var rem = v
            for _ in 0..<12 { rem = (rem << 1) ^ ((rem >> 11) * 0x1f25) }
            let vb = v << 12 | rem
            for i in 0..<18 { let b = (vb >> i) & 1 == 1, a = n - 11 + i % 3, c = i / 3; set(a, c, b); set(c, a, b) }
        }
        var bi = 0, right = n - 1
        while right >= 1 {
            if right == 6 { right = 5 }
            for s in 0..<n { for j in 0..<2 {
                let x = right - j, y = (right + 1) & 2 == 0 ? n - 1 - s : s
                if !fixed[y * n + x], bi < all.count * 8 { m[y * n + x] = (all[bi >> 3] >> (7 - bi & 7)) & 1 == 1; bi += 1 }
            } }
            right -= 2
        }
        func masked(_ k: Int, _ x: Int, _ y: Int) -> Bool {
            switch k {
            case 0: (x + y) % 2 == 0
            case 1: y % 2 == 0
            case 2: x % 3 == 0
            case 3: (x + y) % 3 == 0
            case 4: (x / 3 + y / 2) % 2 == 0
            case 5: x * y % 2 + x * y % 3 == 0
            case 6: (x * y % 2 + x * y % 3) % 2 == 0
            default: ((x + y) % 2 + x * y % 3) % 2 == 0
            }
        }
        func apply(_ k: Int) { for y in 0..<n { for x in 0..<n where !fixed[y * n + x] && masked(k, x, y) { m[y * n + x].toggle() } } }
        var best = 0, low = Int.max
        for k in 0..<8 { apply(k); format(k); let p = Self.penalty(m, n); if p < low { low = p; best = k }; apply(k) }
        apply(best); format(best)
        size = n; version = v; modules = m
    }
    private static func penalty(_ m: [Bool], _ n: Int) -> Int {
        var p = 0
        for swap in [false, true] {
            for i in 0..<n {
                var run = 0, last = false, win = 0
                for j in 0..<n {
                    let c = swap ? m[j * n + i] : m[i * n + j]
                    if j > 0, c == last { run += 1 } else { if run >= 5 { p += run - 2 }; run = 1; last = c }
                    win = (win << 1 | (c ? 1 : 0)) & 0x7ff
                    if j >= 10, win == 0b10111010000 || win == 0b00001011101 { p += 40 }
                }
                if run >= 5 { p += run - 2 }
            }
        }
        var dark = 0
        for y in 0..<n { for x in 0..<n {
            let c = m[y * n + x]
            if c { dark += 1 }
            if x < n - 1, y < n - 1, c == m[y * n + x + 1], c == m[(y + 1) * n + x], c == m[(y + 1) * n + x + 1] { p += 3 }
        } }
        let t = n * n
        return p + ((abs(dark * 20 - t * 10) + t - 1) / t - 1) * 10
    }
}

// MARK: - Conteúdos

enum QRKind: String, CaseIterable, Codable, Identifiable {
    case url, text, wifi, pix, whatsapp, vcard, email, phone, sms, geo, event
    var id: Self { self }
    enum Input { case text, area, url, email, phone, number, bool, date, security }
    struct Field: Identifiable { let id: String, title: String, input: Input; var hint = "" }
    var title: String {
        switch self {
        case .url: "Link (site)"
        case .text: "Texto"
        case .wifi: "Wi-Fi"
        case .pix: "Pix (cobrança)"
        case .whatsapp: "WhatsApp"
        case .vcard: "Cartão de contato"
        case .email: "E-mail"
        case .phone: "Telefone"
        case .sms: "SMS"
        case .geo: "Localização"
        case .event: "Evento (agenda)"
        }
    }
    var fields: [Field] {
        let tel = Field(id: "phone", title: "Telefone com DDD", input: .phone, hint: "+55 11 90000-0000"), msg = Field(id: "message", title: "Mensagem", input: .area)
        switch self {
        case .url: return [.init(id: "url", title: "Endereço", input: .url, hint: "exemplo.com.br")]
        case .text: return [.init(id: "text", title: "Texto", input: .area)]
        case .wifi: return [.init(id: "ssid", title: "Nome da rede", input: .text), .init(id: "password", title: "Senha", input: .text), .init(id: "security", title: "Segurança", input: .security), .init(id: "hidden", title: "Rede oculta", input: .bool)]
        case .pix: return [.init(id: "pix_key", title: "Chave Pix", input: .text, hint: "CPF, CNPJ, e-mail, telefone ou aleatória"), .init(id: "name", title: "Nome de quem recebe", input: .text), .init(id: "city", title: "Cidade", input: .text), .init(id: "amount", title: "Valor (opcional)", input: .number, hint: "10,50"), .init(id: "txid", title: "Identificador (opcional)", input: .text), .init(id: "message", title: "Mensagem", input: .text)]
        case .whatsapp, .sms: return [tel, msg]
        case .vcard: return [.init(id: "first_name", title: "Nome", input: .text), .init(id: "last_name", title: "Sobrenome", input: .text), .init(id: "org", title: "Empresa", input: .text), .init(id: "job_title", title: "Cargo", input: .text), tel, .init(id: "email", title: "E-mail", input: .email), .init(id: "url", title: "Endereço", input: .url, hint: "exemplo.com.br"), .init(id: "address", title: "Endereço", input: .text)]
        case .email: return [.init(id: "email", title: "E-mail", input: .email), .init(id: "subject", title: "Assunto", input: .text), .init(id: "body", title: "Mensagem", input: .area)]
        case .phone: return [tel]
        case .geo: return [.init(id: "latitude", title: "Latitude", input: .number), .init(id: "longitude", title: "Longitude", input: .number)]
        case .event: return [.init(id: "title", title: "Título", input: .text), .init(id: "start", title: "Início", input: .date), .init(id: "end", title: "Fim", input: .date), .init(id: "location", title: "Local", input: .text), .init(id: "description", title: "Descrição", input: .area)]
        }
    }
    /// Texto do código; vazio enquanto falta o campo principal.
    func payload(_ f: [String: String]) -> String {
        func g(_ k: String) -> String { (f[k] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let dial = g("phone").filter { $0.isASCII && ($0.isNumber || $0 == "+") }
        switch self {
        case .url:
            let u = g("url")
            return u.isEmpty ? "" : u.range(of: "^[A-Za-z][A-Za-z0-9+.-]*:", options: .regularExpression) != nil && !Self.hostPort(u) ? u : "https://" + u
        case .text: return f["text"] ?? ""
        case .wifi:
            if g("ssid").isEmpty { return "" }
            let s = g("security").isEmpty ? "WPA" : g("security")
            return "WIFI:T:\(s);S:\(Self.esc(f["ssid"] ?? ""));" + (s == "nopass" ? "" : "P:\(Self.esc(f["password"] ?? ""));") + (g("hidden") == "1" ? "H:true;" : "") + ";"
        case .pix: return g("pix_key").isEmpty ? "" : Self.pix(key: g("pix_key"), name: g("name"), city: g("city"), amount: g("amount"), txid: g("txid"), message: g("message"))
        case .whatsapp:
            let d = dial.filter(\.isNumber)
            return d.isEmpty ? "" : "https://wa.me/\(d)" + (g("message").isEmpty ? "" : "?text=" + Self.url(g("message")))
        case .vcard:
            if g("first_name").isEmpty && g("last_name").isEmpty && g("org").isEmpty { return "" }
            var l = ["BEGIN:VCARD", "VERSION:3.0", "N:\(Self.vesc(g("last_name")));\(Self.vesc(g("first_name")));;;", "FN:" + Self.vesc([g("first_name"), g("last_name")].filter { !$0.isEmpty }.joined(separator: " "))]
            for (k, pre) in [("org", "ORG:"), ("job_title", "TITLE:"), ("phone", "TEL;TYPE=CELL:"), ("email", "EMAIL:"), ("url", "URL:"), ("address", "ADR;TYPE=WORK:;;")] where !g(k).isEmpty { l.append(pre + Self.vesc(g(k)) + (k == "address" ? ";;;;" : "")) }
            return (l + ["END:VCARD"]).joined(separator: "\n")
        case .email:
            if g("email").isEmpty { return "" }
            let q = [("subject", g("subject")), ("body", g("body"))].filter { !$0.1.isEmpty }.map { "\($0.0)=\(Self.url($0.1))" }.joined(separator: "&")
            return "mailto:" + g("email") + (q.isEmpty ? "" : "?" + q)
        case .phone: return dial.isEmpty ? "" : "tel:" + dial
        case .sms: return dial.isEmpty ? "" : "SMSTO:\(dial):" + g("message")
        case .geo:
            guard let a = Double(g("latitude").replacingOccurrences(of: ",", with: ".")), let b = Double(g("longitude").replacingOccurrences(of: ",", with: ".")) else { return "" }
            return "geo:\(a),\(b)"
        case .event:
            if g("title").isEmpty { return "" }
            var l = ["BEGIN:VCALENDAR", "VERSION:2.0", "BEGIN:VEVENT", "SUMMARY:" + Self.vesc(g("title"))]
            for (k, pre) in [("start", "DTSTART:"), ("end", "DTEND:"), ("location", "LOCATION:"), ("description", "DESCRIPTION:")] where !g(k).isEmpty { l.append(pre + Self.vesc(g(k))) }
            return (l + ["END:VEVENT", "END:VCALENDAR"]).joined(separator: "\n")
        }
    }
    /// "exemplo.com:8080" não é um esquema.
    private static func hostPort(_ u: String) -> Bool { u.range(of: "^[^:/]+\\.[^:/]+:[0-9]", options: .regularExpression) != nil }
    private static func esc(_ s: String) -> String { s.reduce(into: "") { if "\\;,:\"".contains($1) { $0 += "\\" }; $0.append($1) } }
    private static func vesc(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: ";", with: "\\;").replacingOccurrences(of: ",", with: "\\,") }
    private static func url(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")) ?? s }
    static func crc16(_ s: String) -> String {
        var c = 0xffff
        for b in s.utf8 { c ^= Int(b) << 8; for _ in 0..<8 { c = c & 0x8000 != 0 ? (c << 1 ^ 0x1021) & 0xffff : c << 1 & 0xffff } }
        return String(format: "%04X", c)
    }
    /// BR Code do Pix (EMV): campos em ASCII sem acentos e CRC16 no fim.
    static func pix(key: String, name: String, city: String, amount: String, txid: String, message: String) -> String {
        func plain(_ s: String, _ n: Int) -> String { String(s.folding(options: .diacriticInsensitive, locale: nil).unicodeScalars.filter { $0.value >= 32 && $0.value < 127 }.map(Character.init).prefix(n)) }
        func tlv(_ id: String, _ v: String) -> String { id + String(format: "%02d", v.count) + v }
        var mai = tlv("00", "br.gov.bcb.pix") + tlv("01", key)
        let msg = plain(message, max(0, 72 - key.count))
        if !msg.isEmpty { mai += tlv("02", msg) }
        var p = tlv("00", "01") + tlv("26", mai) + tlv("52", "0000") + tlv("53", "986")
        // Aceita "1.234,56" e "1234.56".
        let num = amount.contains(",") ? amount.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".") : amount
        if let v = Double(num), v > 0 { p += tlv("54", String(format: "%.2f", v)) }
        let n = plain(name, 25), c = plain(city, 15), t = String(plain(txid, 25).filter { $0.isLetter || $0.isNumber })
        p += tlv("58", "BR") + tlv("59", n.isEmpty ? "N" : n) + tlv("60", c.isEmpty ? "BRASIL" : c) + tlv("62", tlv("05", t.isEmpty ? "***" : t)) + "6304"
        return p + crc16(p)
    }
}

// MARK: - Desenho

struct QRStyle: Codable, Equatable {
    enum Dots: String, Codable, CaseIterable {
        case square, rounded, dots, diamond, vertical, classy
        var title: String { ["square": "Quadrados", "rounded": "Arredondados", "dots": "Pontos", "diamond": "Losangos", "vertical": "Barras", "classy": "Elegante"][rawValue] ?? rawValue }
    }
    enum Eyes: String, Codable, CaseIterable {
        case square, rounded, circle, leaf
        var title: String { ["square": "Quadrado", "rounded": "Arredondado", "circle": "Círculo", "leaf": "Folha"][rawValue] ?? rawValue }
    }
    var dots: Dots = .square, eyes: Eyes = .square
    var color = "#000000", gradient: String?, eyeColor: String?
    var background: String? = "#ffffff"
    var margin = 4.0
    var level: QRMatrix.Level = .medium
    var caption = ""
    /// Imagem em LayerAssets.
    var logo: String?
    var warnings: [String] {
        var w: [String] = []
        let bg = background ?? "#ffffff"
        if LayerColor.contrast(color, bg) < 3 { w.append("Pouco contraste entre a cor e o fundo: alguns celulares não vão ler.") }
        if let gradient, LayerColor.contrast(gradient, bg) < 3 { w.append("O fim do degradê ficou claro demais para o fundo.") }
        if LayerColor.contrast(color, "#000000") > LayerColor.contrast(bg, "#000000") { w.append("Código claro em fundo escuro: muitos leitores só leem escuro no claro.") }
        if margin < 2 { w.append("Margem pequena: deixe pelo menos 2 módulos (o ideal é 4).") }
        return w
    }
}

struct QRArt {
    let matrix: QRMatrix, style: QRStyle
    init(_ text: String, style: QRStyle) throws {
        self.style = style
        // O logotipo cobre módulos: correção máxima.
        matrix = try QRMatrix(text, level: style.logo == nil ? style.level : .high)
    }
    /// Altura em relação à largura (a legenda ocupa uma faixa embaixo).
    var aspect: CGFloat { style.caption.isEmpty ? 1 : 1.13 }

    private static func isEye(_ x: Int, _ y: Int, _ n: Int) -> Bool { (x < 7 && y < 7) || (x >= n - 7 && y < 7) || (x < 7 && y >= n - 7) }
    /// Módulos em unidades de módulo, sem margem.
    private func body(skip: CGRect?) -> CGPath {
        let n = matrix.size, p = CGMutablePath()
        for y in 0..<n { for x in 0..<n where matrix.on(x, y) && !Self.isEye(x, y, n) {
            let X = CGFloat(x), Y = CGFloat(y)
            if let skip, skip.contains(CGPoint(x: X + 0.5, y: Y + 0.5)) { continue }
            let t = matrix.on(x, y - 1), b = matrix.on(x, y + 1), l = matrix.on(x - 1, y), r = matrix.on(x + 1, y)
            switch style.dots {
            case .square: p.addRect(CGRect(x: X, y: Y, width: 1.01, height: 1.01))
            case .dots: p.addEllipse(in: CGRect(x: X + 0.08, y: Y + 0.08, width: 0.84, height: 0.84))
            case .diamond: p.move(to: CGPoint(x: X + 0.5, y: Y)); p.addLine(to: CGPoint(x: X + 1, y: Y + 0.5)); p.addLine(to: CGPoint(x: X + 0.5, y: Y + 1)); p.addLine(to: CGPoint(x: X, y: Y + 0.5)); p.closeSubpath()
            case .rounded: Self.corners(p, CGRect(x: X, y: Y, width: 1, height: 1), t || l ? 0 : 0.5, t || r ? 0 : 0.5, b || r ? 0 : 0.5, b || l ? 0 : 0.5)
            case .vertical: Self.corners(p, CGRect(x: X + 0.11, y: Y, width: 0.78, height: 1.005), t ? 0 : 0.39, t ? 0 : 0.39, b ? 0 : 0.39, b ? 0 : 0.39)
            case .classy: Self.corners(p, CGRect(x: X, y: Y, width: 1, height: 1), 0.45, 0, 0.45, 0)
            }
        } }
        return p
    }
    /// Retângulo com raio próprio em cada canto (sup. esq., sup. dir., inf. dir., inf. esq.).
    private static func corners(_ p: CGMutablePath, _ r: CGRect, _ tl: CGFloat, _ tr: CGFloat, _ br: CGFloat, _ bl: CGFloat) {
        p.move(to: CGPoint(x: r.minX + tl, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - tr, y: r.minY)); if tr > 0 { p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY + tr), radius: tr) }
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - br)); if br > 0 { p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.maxX - br, y: r.maxY), radius: br) }
        p.addLine(to: CGPoint(x: r.minX + bl, y: r.maxY)); if bl > 0 { p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.maxY - bl), radius: bl) }
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + tl)); if tl > 0 { p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.minX + tl, y: r.minY), radius: tl) }
        p.closeSubpath()
    }
    private func eyes() -> CGPath {
        let n = CGFloat(matrix.size), p = CGMutablePath()
        func ring(_ r: CGRect, _ k: CGFloat) {
            switch style.eyes {
            case .square: p.addRect(r)
            case .rounded: p.addPath(CGPath(roundedRect: r, cornerWidth: k, cornerHeight: k, transform: nil))
            case .circle: p.addEllipse(in: r)
            case .leaf: Self.corners(p, r, k, 0, k, 0)
            }
        }
        for o in [CGPoint.zero, CGPoint(x: n - 7, y: 0), CGPoint(x: 0, y: n - 7)] {
            ring(CGRect(x: o.x, y: o.y, width: 7, height: 7), 2.2); ring(CGRect(x: o.x + 1, y: o.y + 1, width: 5, height: 5), 1.4); ring(CGRect(x: o.x + 2, y: o.y + 2, width: 3, height: 3), 1)
        }
        return p
    }
    /// Área livre para o logotipo: 22% do lado, bem abaixo do que a correção H recupera.
    private var logoBox: CGRect? {
        guard style.logo != nil else { return nil }
        let n = CGFloat(matrix.size), s = (n * 0.22).rounded()
        return CGRect(x: (n - s) / 2, y: (n - s) / 2, width: s, height: s)
    }
    func draw(in ctx: CGContext, width w: CGFloat) {
        let n = CGFloat(matrix.size), s = w / (n + style.margin * 2)
        ctx.saveGState(); defer { ctx.restoreGState() }
        if let bg = style.background { ctx.setFillColor(LayerColor.cg(bg)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: w * aspect)) }
        ctx.saveGState()
        ctx.translateBy(x: style.margin * s, y: style.margin * s); ctx.scaleBy(x: s, y: s)
        func paint(_ path: CGPath, _ color: String?) {
            ctx.addPath(path)
            if color == nil, let g = style.gradient {
                ctx.saveGState(); ctx.clip(using: .evenOdd)
                LayerShapes.gradient([LayerColor.cg(style.color), LayerColor.cg(g)], from: .zero, to: CGPoint(x: n, y: n), in: ctx); ctx.restoreGState()
            } else { ctx.setFillColor(LayerColor.cg(color ?? style.color)); ctx.fillPath(using: .evenOdd) }
        }
        // Módulos vizinhos se sobrepõem de leve: preenchimento "winding".
        ctx.addPath(body(skip: logoBox))
        if let g = style.gradient { ctx.saveGState(); ctx.clip(); LayerShapes.gradient([LayerColor.cg(style.color), LayerColor.cg(g)], from: .zero, to: CGPoint(x: n, y: n), in: ctx); ctx.restoreGState() }
        else { ctx.setFillColor(LayerColor.cg(style.color)); ctx.fillPath() }
        paint(eyes(), style.eyeColor)
        if let box = logoBox, let id = style.logo, let im = LayerAssets.image(id) {
            if let bg = style.background { ctx.setFillColor(LayerColor.cg(bg)); ctx.addPath(LayerShapes.rounded(box, box.width * 0.18)); ctx.fillPath() }
            let inner = box.insetBy(dx: box.width * 0.08, dy: box.width * 0.08), k = min(inner.width / CGFloat(im.width), inner.height / CGFloat(im.height))
            let size = CGSize(width: CGFloat(im.width) * k, height: CGFloat(im.height) * k)
            ctx.interpolationQuality = .high
            ctx.drawUpright(im, in: CGRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height))
        }
        ctx.restoreGState()
        if !style.caption.isEmpty {
            var fs = w * 0.062
            while fs > 6, LayerFont.width(LayerFont.line(style.caption, font: LayerFont.make("sans", size: fs, bold: true, italic: false))) > w * 0.92 { fs *= 0.94 }
            LayerFont.drawText(style.caption, font: LayerFont.make("sans", size: fs, bold: true, italic: false), in: ctx, x: w / 2, mid: w * 1.05, color: LayerColor.cg(style.color))
        }
    }
    func image(_ width: Int) -> CGImage? {
        guard let c = CreateImageIO.canvas(width, Int((CGFloat(width) * aspect).rounded())) else { return nil }
        draw(in: c, width: CGFloat(width)); return c.makeImage()
    }
    func pdf(width w: CGFloat = 400) throws -> Data {
        let out = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: w, height: w * aspect)
        guard let sink = CGDataConsumer(data: out), let c = CGContext(consumer: sink, mediaBox: &box, nil) else { throw MediaFailure.noExport }
        c.beginPDFPage(nil); c.translateBy(x: 0, y: box.height); c.scaleBy(x: 1, y: -1); draw(in: c, width: w); c.endPDFPage(); c.closePDF()
        return out as Data
    }
    /// Vetor com os mesmos estilos (todos os formatos de módulo, degradê, logotipo e legenda).
    func svg(_ side: Int = 1000) -> String {
        let n = CGFloat(matrix.size), full = n + style.margin * 2
        func hex(_ c: String) -> String { String(c.prefix(7)) }
        func d(_ path: CGPath) -> String {
            var s = ""
            func f(_ p: CGPoint) -> String { String(format: "%.3f %.3f", locale: Locale(identifier: "en_US_POSIX"), Double(p.x + style.margin), Double(p.y + style.margin)) }
            path.applyWithBlock { e in
                let p = e.pointee.points
                switch e.pointee.type {
                case .moveToPoint: s += "M" + f(p[0])
                case .addLineToPoint: s += "L" + f(p[0])
                case .addQuadCurveToPoint: s += "Q" + f(p[0]) + " " + f(p[1])
                case .addCurveToPoint: s += "C" + f(p[0]) + " " + f(p[1]) + " " + f(p[2])
                case .closeSubpath: s += "Z"
                @unknown default: break
                }
            }
            return s
        }
        var o = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(side)\" height=\"\(Int(CGFloat(side) * aspect))\" viewBox=\"0 0 \(full) \(full * aspect)\">"
        if let bg = style.background { o += "<rect width=\"100%\" height=\"100%\" fill=\"\(hex(bg))\"/>" }
        var paint = hex(style.color)
        if let g = style.gradient {
            o += "<defs><linearGradient id=\"g\" gradientUnits=\"userSpaceOnUse\" x1=\"\(style.margin)\" y1=\"\(style.margin)\" x2=\"\(style.margin + n)\" y2=\"\(style.margin + n)\"><stop offset=\"0\" stop-color=\"\(paint)\"/><stop offset=\"1\" stop-color=\"\(hex(g))\"/></linearGradient></defs>"
            paint = "url(#g)"
        }
        o += "<path d=\"\(d(body(skip: logoBox)))\" fill=\"\(paint)\"/><path fill-rule=\"evenodd\" d=\"\(d(eyes()))\" fill=\"\(style.eyeColor.map(hex) ?? paint)\"/>"
        if let b = logoBox, let id = style.logo, let im = LayerAssets.image(id), let png = try? CreateImageIO.data(CreateImageIO.scaled(im, max: 512), type: .png) {
            let i = b.insetBy(dx: b.width * 0.08, dy: b.width * 0.08)
            o += "<image x=\"\(i.minX + style.margin)\" y=\"\(i.minY + style.margin)\" width=\"\(i.width)\" height=\"\(i.height)\" href=\"data:image/png;base64,\(png.base64EncodedString())\"/>"
        }
        if !style.caption.isEmpty {
            let t = style.caption.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            let w = LayerFont.width(LayerFont.line(style.caption, font: LayerFont.make("sans", size: 100, bold: true, italic: false))) / 100, fs = min(full * 0.062, full * 0.92 / max(0.1, w))
            o += "<text x=\"\(full / 2)\" y=\"\(full * 1.05 + fs * 0.35)\" text-anchor=\"middle\" font-family=\"Helvetica, Arial, sans-serif\" font-weight=\"700\" font-size=\"\(fs)\" fill=\"\(hex(style.color))\">\(t)</text>"
        }
        return o + "</svg>"
    }
}
