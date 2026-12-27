import LocalAuthentication
import PhotosUI
import SwiftUI

@main
struct ExplorerApp: App {
    @StateObject private var library = MediaLibrary.shared
    @StateObject private var music = MusicQueue.shared
    @StateObject private var lock = AppLock.shared
    @Environment(\.scenePhase) private var phase
    @AppStorage("lang") private var lang = "auto"

    init() {
        AppLanguage.apply()
        AIAudio.install()
        _ = DownloadCenter.shared
        _ = CloudAccounts.shared
        TempFolder.sweep(); FileTrash.shared.purge()
        #if DEBUG
        DemoFiles.prepare()
        #endif
    }
    var body: some Scene {
        WindowGroup {
            ExplorerRoot(library: library, music: music).id(lang).environment(\.locale, AppLanguage.locale)
                .overlay { if lock.locked { LockScreen() } }
                .themed().onOpenURL { Explorer.shared.arrived($0) }
        }
        .onChange(of: phase) {
            switch phase {
            case .active: lock.resume(); Explorer.shared.refresh(); ImportCenter.shared.receiveShared(); Task { await library.refreshFolders() }
            case .background: lock.leave(); NotificationCenter.default.post(name: .gcpFlush, object: nil); library.flush()
            default: break
            }
        }
        .backgroundTask(.urlSession(DownloadCenter.sessionID)) { await DownloadCenter.shared.backgroundEvents() }
        .commands { ExplorerCommands() }
    }
}

struct ExplorerCommands: Commands {
    private var ex: Explorer { .shared }
    var body: some Commands {
        CommandGroup(replacing: .newItem) { Button("Importar do app Arquivos") { Importer.shared.files = true }.keyboardShortcut("o") }
        CommandMenu("Ir") {
            Button("Voltar") { ex.active.goBack() }.keyboardShortcut("[")
            Button("Avançar") { ex.active.goAhead() }.keyboardShortcut("]")
            Button("Pasta acima") { ex.active.up() }.keyboardShortcut(.upArrow)
            Divider()
            Button("Início") { ex.section = .home }.keyboardShortcut("1")
            Button("Arquivos") { ex.section = .files }.keyboardShortcut("2")
            Button("Ferramentas de PDF") { ex.section = .pdf }.keyboardShortcut("3")
            Button("Mídia") { ex.section = .media }.keyboardShortcut("4")
            Button("Navegador") { ex.section = .browser }.keyboardShortcut("5")
            Button("Configurações") { ex.section = .settings }.keyboardShortcut(",")
        }
        CommandMenu("Visualizar") {
            Button("Dois painéis") { ex.section = .files; ex.dual.toggle() }.keyboardShortcut("d")
            Button("Grade ou lista") { ex.grid.toggle() }.keyboardShortcut("g")
            Button("Atualizar") { ex.active.reload() }.keyboardShortcut("r")
        }
    }
}

/// Bloqueio com Face ID, Touch ID ou o código do aparelho.
@MainActor
final class AppLock: ObservableObject {
    static let shared = AppLock()
    @Published private(set) var locked: Bool
    @Published var enabled: Bool { didSet { UserDefaults.standard.set(enabled, forKey: "ex.lock") } }
    private var left: Date?, asking = false
    private init() { let e = UserDefaults.standard.bool(forKey: "ex.lock"); enabled = e; locked = e }
    func leave() { left = Date() }
    /// Um minuto de tolerância para ir a outro app e voltar.
    func resume() { if enabled, let l = left, Date().timeIntervalSince(l) > 60 { locked = true }; left = nil; if locked { unlock() } }
    func unlock() {
        guard !asking else { return }; asking = true
        Task { if await Self.check() { locked = false }; asking = false }
    }
    /// Pede confirmação antes de ligar, para ninguém ficar de fora.
    func turn(_ on: Bool) { Task { if await Self.check() { enabled = on } } }
    private static func check() async -> Bool { (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: L("Abrir seus arquivos"))) ?? false }
}
struct LockScreen: View {
    @Environment(\.palette) private var p
    var body: some View {
        VStack(spacing: 18) { Image(systemName: "lock.fill").font(.system(size: 46)).foregroundStyle(p.accent); Text("GCP Explorer bloqueado").font(.title2.bold()); Button("Desbloquear") { AppLock.shared.unlock() }.buttonStyle(.gcpPrimary) }
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(p.background).ignoresSafeArea()
    }
}
