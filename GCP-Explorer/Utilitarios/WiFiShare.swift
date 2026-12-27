import Foundation
import Network
import SwiftUI

/// Página para enviar e baixar arquivos do computador pela mesma rede, protegida por um código.
@MainActor
final class WiFiShare: ObservableObject {
    static let shared = WiFiShare()
    @Published private(set) var address: String?
    @Published private(set) var code = ""
    @Published private(set) var error: String?
    @Published private(set) var received = 0
    private var server: ShareServer?

    func start() {
        guard server == nil else { return }
        code = String(format: "%06d", Int.random(in: 0...999_999)); error = nil; received = 0
        guard let ip = Self.address() else { error = L("Conecte o iPad a uma rede Wi‑Fi."); return }
        let s = ShareServer(root: Places.shared.app.base, code: code) { Task { @MainActor in WiFiShare.shared.received += 1; Explorer.shared.refresh() } }
        server = s
        Task {
            do { let port = try await s.start(); address = "http://\(ip):\(port)"; UIApplication.shared.isIdleTimerDisabled = true }
            catch { self.error = error.localizedDescription; server = nil }
        }
    }
    func stop() { server?.stop(); server = nil; address = nil; UIApplication.shared.isIdleTimerDisabled = false }
    private static func address() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?, found: [String: String] = [:]
        guard getifaddrs(&list) == 0 else { return nil }; defer { freeifaddrs(list) }
        var p = list
        while let i = p { defer { p = i.pointee.ifa_next }
            guard let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET) else { continue }
            var h = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(a, socklen_t(a.pointee.sa_len), &h, socklen_t(h.count), nil, 0, NI_NUMERICHOST) == 0 { found[String(cString: i.pointee.ifa_name)] = String(cString: h) }
        }
        return found["en0"] ?? found["en1"] ?? found.first { $0.key.hasPrefix("en") || $0.key.hasPrefix("bridge") }?.value
    }
}

/// Servidor HTTP mínimo: listar, baixar e enviar, sempre dentro da pasta do app e só com o código certo.
final class ShareServer: @unchecked Sendable {
    private let root: URL, code: String, changed: @Sendable () -> Void
    private let token = Data((0..<24).map { _ in UInt8.random(in: 0...255) }).urlSafe
    private let queue = DispatchQueue(label: "gcp.wifi"), lock = NSLock()
    private var listener: NWListener?, open: [ObjectIdentifier: NWConnection] = [:], misses = 0
    init(root: URL, code: String, changed: @escaping @Sendable () -> Void) { self.root = root.resolvingSymlinksInPath(); self.code = code; self.changed = changed }

    func start() async throws -> UInt16 {
        let l = try (try? NWListener(using: .tcp, on: 8080)) ?? NWListener(using: .tcp); listener = l
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        do { try await ready(l) } catch { let r = try NWListener(using: .tcp); listener = r; r.newConnectionHandler = { [weak self] c in self?.accept(c) }; try await ready(r); return r.port?.rawValue ?? 0 }
        return l.port?.rawValue ?? 0
    }
    private func ready(_ l: NWListener) async throws {
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            var done = false
            l.stateUpdateHandler = { s in guard !done else { return }; switch s { case .ready: done = true; k.resume(); case .failed(let e): done = true; k.resume(throwing: e); case .cancelled: done = true; k.resume(throwing: CancellationError()); default: break } }
            l.start(queue: queue)
        }
    }
    func stop() { listener?.cancel(); lock.withLock { open.values.forEach { $0.cancel() }; open = [:] } }
    private func accept(_ c: NWConnection) {
        lock.withLock { open[ObjectIdentifier(c)] = c }
        c.stateUpdateHandler = { [weak self] s in switch s { case .failed, .cancelled: self?.lock.withLock { self?.open[ObjectIdentifier(c)] = nil }; default: break } }
        c.start(queue: queue); Task { await self.serve(c); c.cancel() }
    }
    private func read(_ c: NWConnection, _ max: Int) async throws -> Data? {
        try await withCheckedThrowingContinuation { k in c.receive(minimumIncompleteLength: 1, maximumLength: max) { d, _, end, e in if let e { k.resume(throwing: e) } else if let d, !d.isEmpty { k.resume(returning: d) } else { k.resume(returning: end ? nil : Data()) } } }
    }
    private func write(_ c: NWConnection, _ d: Data) async throws { try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in c.send(content: d, completion: .contentProcessed { e in if let e { k.resume(throwing: e) } else { k.resume() } }) } }
    private func reply(_ c: NWConnection, _ status: String, _ type: String, _ body: Data, _ extra: String = "") async throws {
        try await write(c, Data("HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nX-Frame-Options: DENY\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\(extra)\r\n".utf8) + body)
    }
    private func fail(_ c: NWConnection, _ s: String) async throws { try await reply(c, s, "text/plain; charset=utf-8", Data(s.utf8)) }

    /// Resolve um caminho pedido pela rede e recusa qualquer coisa fora da pasta do app.
    func resolve(_ p: String) -> URL? {
        let parts = p.split(separator: "/").map(String.init)
        guard !parts.contains(where: { $0 == ".." || $0.hasPrefix(".") || $0.contains("\0") }) else { return nil }
        let u = parts.reduce(root) { $0.appendingPathComponent($1) }.resolvingSymlinksInPath()
        return u.path == root.path || u.path.hasPrefix(root.path + "/") ? u : nil
    }

    private func serve(_ c: NWConnection) async {
        do {
            var buf = Data(), cut: Range<Data.Index>?
            while cut == nil { guard buf.count < 32768, let d = try await read(c, 16384) else { return }; buf.append(d); cut = buf.range(of: Data("\r\n\r\n".utf8)) }
            guard let cut else { return }
            let lines = String(decoding: buf[..<cut.lowerBound], as: UTF8.self).components(separatedBy: "\r\n"), first = lines[0].split(separator: " ")
            guard first.count >= 2, let url = URLComponents(string: String(first[1])) else { try await fail(c, "400 Bad Request"); return }
            var head: [String: String] = [:]; for l in lines.dropFirst() { if let i = l.firstIndex(of: ":") { head[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces) } }
            let method = String(first[0]), rest = Data(buf[cut.upperBound...]), length = head["content-length"].flatMap(Int.init) ?? 0
            func q(_ n: String) -> String { url.queryItems?.first { $0.name == n }?.value ?? "" }
            guard length >= 0 else { try await fail(c, "400 Bad Request"); return }
            if url.path == "/" { try await reply(c, "200 OK", "text/html; charset=utf-8", Data(Self.page.utf8), "Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'\r\n"); return }
            if url.path == "/entrar", method == "POST" {
                guard length < 64 else { try await fail(c, "400 Bad Request"); return }
                var b = rest; while b.count < length { guard let d = try await read(c, 64) else { return }; b.append(d) }
                // Dez erros encerram o compartilhamento: um código de 6 dígitos não pode ser adivinhado.
                if lock.withLock({ misses }) >= 10 { try await fail(c, "429 Too Many Requests"); return }
                if String(decoding: b, as: UTF8.self) == code { try await reply(c, "200 OK", "text/plain", Data("ok".utf8), "Set-Cookie: gcp=\(token); Path=/; HttpOnly; SameSite=Strict\r\n") }
                else { lock.withLock { misses += 1 }; try await Task.sleep(for: .milliseconds(700)); try await fail(c, "403 Forbidden") }
                return
            }
            let cookies = (head["cookie"] ?? "").split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            guard cookies.contains("gcp=" + token) else { try await fail(c, "401 Unauthorized"); return }
            guard let at = resolve(q("p")) else { try await fail(c, "404 Not Found"); return }
            switch (method, url.path) {
            case ("GET", "/lista"):
                let l = (try? FileManager.default.contentsOfDirectory(at: at, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey], options: .skipsHiddenFiles)) ?? []
                let j = l.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }.map { u -> [String: Any] in let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]); return ["n": u.lastPathComponent, "d": v?.isDirectory == true, "s": v?.fileSize ?? 0] }
                try await reply(c, "200 OK", "application/json", try JSONSerialization.data(withJSONObject: j))
            case ("GET", "/baixar"):
                let v = try? at.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                guard v?.isDirectory == false, let h = try? FileHandle(forReadingFrom: at) else { try await fail(c, "404 Not Found"); return }
                defer { try? h.close() }
                var ok = CharacterSet.alphanumerics; ok.insert(charactersIn: "-._~")
                try await write(c, Data("HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: \(v?.fileSize ?? 0)\r\nContent-Disposition: attachment; filename*=UTF-8''\(at.lastPathComponent.addingPercentEncoding(withAllowedCharacters: ok) ?? "arquivo")\r\nConnection: close\r\n\r\n".utf8))
                while let d = try h.read(upToCount: 1 << 18), !d.isEmpty { try await write(c, d) }
            case ("POST", "/enviar"):
                let dir = try TempFolder.make(); defer { try? FileManager.default.removeItem(at: dir) }
                let tmp = dir.appendingPathComponent("a"); FileManager.default.createFile(atPath: tmp.path, contents: nil)
                let h = try FileHandle(forWritingTo: tmp); var n = min(rest.count, length)
                do {
                    try h.write(contentsOf: rest.prefix(length))
                    while n < length { guard let d = try await read(c, 1 << 18) else { throw CocoaError(.fileReadUnknown) }; let p = d.prefix(length - n); try h.write(contentsOf: p); n += p.count }
                    try h.close()
                } catch { try? h.close(); try await fail(c, "500 Internal Server Error"); return }
                try lock.withLock { try FileManager.default.moveItem(at: tmp, to: FileNames.free(in: at, FileNames.safe(q("n")))) }
                changed(); try await reply(c, "200 OK", "text/plain", Data("ok".utf8))
            default: try await fail(c, "404 Not Found")
            }
        } catch {}
    }

    private static let page = """
    <!doctype html><html lang="pt-BR"><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>GCP Explorer</title><style>
    :root{color-scheme:light dark;--b:#f6f7fb;--c:#fff;--t:#1b1f33;--d:#5c6280;--a:#4f5ee8}@media(prefers-color-scheme:dark){:root{--b:#0f1220;--c:#181c2e;--t:#e6e8f2;--d:#8d93ad;--a:#8b9cff}}
    body{font:16px system-ui;background:var(--b);color:var(--t);max-width:820px;margin:40px auto;padding:0 20px}h1{font-size:26px;margin:0 0 4px}p{color:var(--d);margin:0 0 20px}
    .c{background:var(--c);border-radius:16px;padding:18px;margin-bottom:16px}button,.b{background:var(--a);color:var(--b);border:0;border-radius:10px;padding:11px 18px;font:600 15px system-ui;cursor:pointer}
    input[type=text]{font:26px ui-monospace;letter-spacing:8px;width:200px;padding:8px;border-radius:10px;border:1px solid var(--d);background:var(--b);color:var(--t)}
    #z{border:2px dashed var(--d);text-align:center;padding:34px}#z.o{border-color:var(--a)}li{list-style:none;padding:11px 4px;border-top:1px solid #8883;display:flex;justify-content:space-between;cursor:pointer}ul{padding:0;margin:0}small{color:var(--d)}#s{margin-top:12px}</style>
    <h1>GCP Explorer</h1><p>Arquivos do iPad nesta rede</p><div class="c" id="l"><form><input type="text" id="k" inputmode="numeric" maxlength="6" autocomplete="off" aria-label="Código"> <button>Entrar</button><div id="e"></div></form></div>
    <div id="m" hidden><div class="c" id="z">Solte arquivos aqui ou <label class="b">escolha<input type="file" id="f" multiple hidden></label><div id="s"></div></div><div class="c"><b id="w"></b><ul id="u"></ul></div></div><script>
    const $=i=>document.getElementById(i);let p='';const E=encodeURIComponent;
    $('l').firstChild.onsubmit=async e=>{e.preventDefault();const r=await fetch('/entrar',{method:'POST',body:$('k').value});if(r.ok){$('l').hidden=true;$('m').hidden=false;list()}else $('e').textContent=r.status==429?'Muitas tentativas. Reinicie no iPad.':'Código incorreto.'};
    async function list(){const r=await fetch('/lista?p='+E(p));if(!r.ok)return;const j=await r.json();$('w').textContent='Meu iPad'+(p?' / '+p.split('/').join(' / '):'');$('u').textContent='';if(p)row('← Voltar','',()=>{p=p.split('/').slice(0,-1).join('/');list()});
    for(const f of j){const q=p?p+'/'+f.n:f.n;row((f.d?'📁 ':'')+f.n,f.d?'':size(f.s),()=>{if(f.d){p=q;list()}else location='/baixar?p='+E(q)})}}
    function row(a,b,f){const l=document.createElement('li'),s=document.createElement('span'),m=document.createElement('small');s.textContent=a;m.textContent=b;l.append(s,m);l.onclick=f;$('u').append(l)}
    const size=n=>n>1e9?(n/1e9).toFixed(1)+' GB':n>1e6?(n/1e6).toFixed(1)+' MB':Math.ceil(n/1e3)+' KB';
    async function send(fs){for(const f of fs){await new Promise(d=>{const x=new XMLHttpRequest;x.open('POST','/enviar?p='+E(p)+'&n='+E(f.name));x.upload.onprogress=e=>$('s').textContent=f.name+' · '+Math.round(e.loaded/e.total*100)+'%';x.onload=()=>{$('s').textContent=x.status==200?f.name+' enviado':'Falha ao enviar '+f.name;d()};x.onerror=()=>{$('s').textContent='Falha ao enviar '+f.name;d()};x.send(f)})}list()}
    $('f').onchange=e=>send([...e.target.files]);const z=$('z');z.ondragover=e=>{e.preventDefault();z.className='c o'};z.ondragleave=()=>z.className='c';z.ondrop=e=>{e.preventDefault();z.className='c';send([...e.dataTransfer.files])}</script></html>
    """
}

struct WiFiShareView: View {
    @ObservedObject private var w = WiFiShare.shared
    @Environment(\.palette) private var p
    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Image(systemName: "wifi").font(.system(size: 54, weight: .semibold)).foregroundStyle(p.accent).symbolEffect(.variableColor.iterative, isActive: w.address != nil).padding(.top, 30)
                Text("Troque arquivos com o computador").font(.title2.bold()).multilineTextAlignment(.center)
                Text("Sem cabo e sem internet: basta estar na mesma rede.").foregroundStyle(p.dim).multilineTextAlignment(.center)
                if let a = w.address {
                    VStack(spacing: 16) {
                        VStack(spacing: 4) { Text("1. No navegador do computador, abra").font(.subheadline).foregroundStyle(p.dim); Text(verbatim: a).font(.title2.monospaced().bold()).textSelection(.enabled) }
                        VStack(spacing: 4) { Text("2. Digite o código").font(.subheadline).foregroundStyle(p.dim); Text(verbatim: w.code).font(.system(size: 40, weight: .bold, design: .monospaced)).kerning(6) }
                        if w.received > 0 { Label(L("{0} arquivos recebidos", w.received), systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                    }.padding(24).frame(maxWidth: 460).background(p.surface, in: RoundedRectangle(cornerRadius: 22))
                    Text("Mantenha esta tela aberta durante o envio. Use só em redes de confiança: a conexão local não é criptografada.").font(.footnote).foregroundStyle(p.dim).multilineTextAlignment(.center).frame(maxWidth: 420)
                    Button("Encerrar") { w.stop() }.buttonStyle(.gcp)
                } else { Button { w.start() } label: { Label("Começar", systemImage: "play.fill").padding(.horizontal, 20) }.buttonStyle(.gcpPrimary) }
                if let e = w.error { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            }.padding(24).frame(maxWidth: .infinity)
        }.background(p.background).navigationTitle("Transferência por Wi‑Fi").navigationBarTitleDisplayMode(.inline).onDisappear { w.stop() }
    }
}
