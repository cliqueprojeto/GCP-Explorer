import SwiftUI
import WebKit

/// Navegador que salva qualquer arquivo na pasta Downloads do app.
@MainActor
final class WebSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    static let shared = WebSession()
    let view: WKWebView
    @Published var address = ""
    @Published private(set) var progress = 0.0
    @Published private(set) var loading = false
    @Published private(set) var canBack = false
    @Published private(set) var canAhead = false
    @Published private(set) var started = false
    @Published private(set) var downloads: [Item] = []
    @Published var failure: String?
    @MainActor final class Item: ObservableObject, Identifiable { let id = UUID(); let name: String; @Published var progress = 0.0; @Published var state = 0; let file: URL, dir: URL; weak var job: WKDownload?; fileprivate var watch: NSKeyValueObservation?; init(_ n: String, _ f: URL, _ d: URL) { name = n; file = f; dir = d } }
    private var items: [ObjectIdentifier: Item] = [:], watches: [NSKeyValueObservation] = []
    private override init() {
        let c = WKWebViewConfiguration(); c.allowsInlineMediaPlayback = true; c.allowsAirPlayForMediaPlayback = true
        view = WKWebView(frame: .zero, configuration: c); super.init()
        view.navigationDelegate = self; view.uiDelegate = self; view.allowsBackForwardNavigationGestures = true
        view.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        watches = [view.observe(\.estimatedProgress) { [weak self] v, _ in MainActor.assumeIsolated { self?.progress = v.estimatedProgress } }, view.observe(\.isLoading) { [weak self] v, _ in MainActor.assumeIsolated { self?.loading = v.isLoading } },
                   view.observe(\.canGoBack) { [weak self] v, _ in MainActor.assumeIsolated { self?.canBack = v.canGoBack } }, view.observe(\.canGoForward) { [weak self] v, _ in MainActor.assumeIsolated { self?.canAhead = v.canGoForward } },
                   view.observe(\.url) { [weak self] v, _ in MainActor.assumeIsolated { if let u = v.url?.absoluteString, u != "about:blank" { self?.address = u } } }]
    }
    func go(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespaces); guard !t.isEmpty else { return }
        var u: URL?
        if t.hasPrefix("http://") || t.hasPrefix("https://") { u = URL(string: t) } else if !t.contains(" "), t.contains(".") { u = URL(string: "https://" + t) }
        if u == nil { var c = URLComponents(string: "https://duckduckgo.com/")!; c.queryItems = [URLQueryItem(name: "q", value: t)]; u = c.url }
        if let u { started = true; failure = nil; view.load(URLRequest(url: u)) }
    }
    func savePage() { if let u = view.url { view.startDownload(using: URLRequest(url: u)) { $0.delegate = self } } }
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
        if a.shouldPerformDownload { return .download }
        return ["http", "https", "about", "blob", "data"].contains(a.request.url?.scheme ?? "") ? .allow : .cancel
    }
    func webView(_ w: WKWebView, decidePolicyFor r: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let attach = (r.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") == true
        return attach || !r.canShowMIMEType ? .download : .allow
    }
    func webView(_ w: WKWebView, navigationAction: WKNavigationAction, didBecome d: WKDownload) { d.delegate = self }
    func webView(_ w: WKWebView, navigationResponse: WKNavigationResponse, didBecome d: WKDownload) { d.delegate = self }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { let c = (e as NSError).code; if c != 102, c != NSURLErrorCancelled { failure = e.localizedDescription } }
    func webView(_ w: WKWebView, didCommit n: WKNavigation!) { failure = nil }
    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { if a.targetFrame == nil { w.load(a.request) }; return nil }

    static var folder: FolderRef { FolderRef(source: Places.appID, path: "Downloads", name: "Downloads") }
    func download(_ d: WKDownload, decideDestinationUsing r: URLResponse, suggestedFilename s: String) async -> URL? {
        guard let dir = try? TempFolder.make() else { return nil }
        let n = FileNames.safe(s), i = Item(n, dir.appendingPathComponent(n), dir); i.job = d
        i.watch = d.progress.observe(\.fractionCompleted) { p, _ in let v = p.fractionCompleted; Task { @MainActor in i.progress = v } }
        items[ObjectIdentifier(d)] = i; downloads.insert(i, at: 0); return i.file
    }
    func downloadDidFinish(_ d: WKDownload) {
        guard let i = items.removeValue(forKey: ObjectIdentifier(d)) else { return }
        Task {
            defer { try? FileManager.default.removeItem(at: i.dir) }
            do { try FileManager.default.createDirectory(at: Places.shared.app.url("Downloads"), withIntermediateDirectories: true); try await Transfers.store([i.file], to: Self.folder); i.state = 1; i.progress = 1; Busy.shared.say(L("Salvo em Downloads: {0}", i.name)) }
            catch { i.state = 2; failure = error.localizedDescription }
        }
    }
    func download(_ d: WKDownload, didFailWithError e: Error, resumeData: Data?) { if let i = items.removeValue(forKey: ObjectIdentifier(d)) { i.state = 2; try? FileManager.default.removeItem(at: i.dir) } }
}

struct WebBrowserView: View {
    @ObservedObject private var s = WebSession.shared
    @State private var list = false
    @FocusState private var typing: Bool
    @Environment(\.palette) private var p
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                icon("chevron.left", "Voltar") { s.view.goBack() }.disabled(!s.canBack)
                icon("chevron.right", "Avançar") { s.view.goForward() }.disabled(!s.canAhead)
                TextField("Endereço ou busca", text: $s.address).focused($typing).keyboardType(.webSearch).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.go).onSubmit { s.go(s.address) }
                    .padding(.horizontal, 14).frame(height: 40).background(p.surface, in: Capsule())
                icon(s.loading ? "xmark" : "arrow.clockwise", s.loading ? "Parar" : "Recarregar") { if s.loading { s.view.stopLoading() } else { s.view.reload() } }.disabled(!s.started)
                icon("square.and.arrow.down", "Baixar esta página ou arquivo") { s.savePage() }.disabled(!s.started)
                icon("arrow.down.circle", "Downloads") { list = true }.popover(isPresented: $list) { downloads.frame(minWidth: 320, minHeight: 300).themed() }
            }.padding(10).background(p.panel)
            if s.loading { ProgressView(value: s.progress).progressViewStyle(.linear) }
            if let f = s.failure { Label(f, systemImage: "wifi.exclamationmark").font(.footnote).padding(10).frame(maxWidth: .infinity).background(p.surface) }
            if s.started { Web(view: s.view) }
            else { ContentUnavailableView("Navegador", systemImage: "globe", description: Text("Abra um site e baixe arquivos direto para a pasta Downloads.")).frame(maxHeight: .infinity) }
        }.background(p.background).navigationTitle("Navegador").navigationBarTitleDisplayMode(.inline)
    }
    private func icon(_ i: String, _ t: String, _ f: @escaping () -> Void) -> some View { Button(action: f) { Image(systemName: i).frame(width: 40, height: 40).contentShape(Rectangle()) }.hoverEffect(.highlight).accessibilityLabel(Text(L(t))) }
    private var downloads: some View {
        List {
            if s.downloads.isEmpty { Text("Nenhum download nesta sessão.").foregroundStyle(.secondary) }
            ForEach(s.downloads) { Row(i: $0) }
            Button("Abrir a pasta Downloads", systemImage: "folder") { list = false; try? FileManager.default.createDirectory(at: Places.shared.app.url("Downloads"), withIntermediateDirectories: true); Explorer.shared.show(WebSession.folder) }
        }
    }
    private struct Row: View {
        @ObservedObject var i: WebSession.Item
        var body: some View {
            HStack { VStack(alignment: .leading) { Text(i.name).lineLimit(1); if i.state == 0 { ProgressView(value: i.progress) } }; Spacer(); if i.state == 0 { Button("Cancelar", systemImage: "xmark.circle") { i.job?.cancel { _ in }; i.state = 2 }.labelStyle(.iconOnly).buttonStyle(.borderless) } else { Image(systemName: i.state == 1 ? "checkmark.circle.fill" : "xmark.circle").foregroundStyle(i.state == 1 ? .green : .red) } }
        }
    }
    private struct Web: UIViewRepresentable { let view: WKWebView; func makeUIView(context: Context) -> WKWebView { view }; func updateUIView(_: WKWebView, context: Context) {} }
}
