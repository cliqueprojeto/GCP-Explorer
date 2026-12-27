import AVFoundation
import Network
import Photos
import Speech
import SwiftUI

/// Permissões do iPadOS usadas pelo app. O sistema mostra cada pergunta uma única vez; depois, só em Ajustes.
@MainActor
final class Permissions: ObservableObject {
    enum Kind: String, CaseIterable, Identifiable { case camera, photos, microphone, speech, network; var id: String { rawValue } }
    enum Status { case ask, allowed, partial, denied }
    @Published private(set) var status: [Kind: Status] = [:]
    @Published private(set) var asking = false

    init() { refresh() }
    func refresh() { for k in Kind.allCases { status[k] = Self.current(k) } }
    var pending: Bool { status.values.contains(.ask) }
    var blocked: Bool { status.values.contains(.denied) }

    private static func current(_ k: Kind) -> Status {
        switch k {
        case .camera:
            switch AVCaptureDevice.authorizationStatus(for: .video) { case .authorized: .allowed; case .notDetermined: .ask; default: .denied }
        // O sistema não informa a resposta da rede local; guardamos só se já foi pedida.
        case .network: UserDefaults.standard.bool(forKey: "ex.rede") ? .allowed : .ask
        case .photos:
            switch PHPhotoLibrary.authorizationStatus(for: .readWrite) { case .authorized: .allowed; case .limited: .partial; case .notDetermined: .ask; default: .denied }
        case .microphone:
            switch AVAudioApplication.shared.recordPermission { case .granted: .allowed; case .undetermined: .ask; default: .denied }
        case .speech:
            switch SFSpeechRecognizer.authorizationStatus() { case .authorized: .allowed; case .notDetermined: .ask; default: .denied }
        }
    }
    func ask(_ k: Kind) async {
        guard status[k] == .ask else { return }
        switch k {
        case .camera: _ = await AVCaptureDevice.requestAccess(for: .video)
        case .network:
            // Procurar aparelhos na rede é o que faz o sistema perguntar.
            let b = NWBrowser(for: .bonjour(type: "_http._tcp", domain: nil), using: .tcp); b.start(queue: .main); try? await Task.sleep(for: .seconds(1.5)); b.cancel(); UserDefaults.standard.set(true, forKey: "ex.rede")
        case .photos: _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        case .microphone: _ = await AVAudioApplication.requestRecordPermission()
        case .speech: _ = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        }
        refresh()
    }
    func askAll() async {
        asking = true; defer { asking = false }
        for k in Kind.allCases { await ask(k) }
    }
}

/// Primeira abertura e Configurações: libera os acessos e ensina a tornar o app o padrão das mídias.
struct PermissionsView: View {
    var firstRun = false
    @StateObject private var perms = Permissions()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.palette) private var p
    var body: some View {
        Form {
            Section {
                row(.camera, "camera", "Câmera", "Digitalizar documentos e ler QR Code")
                row(.photos, "photo.on.rectangle", "Fotos", "Importar álbuns e salvar o que você exportar")
                row(.microphone, "mic", "Microfone", "Gravar, narrar filmes, karaokê e afinador")
                row(.speech, "text.bubble", "Reconhecimento de fala", "Transcrever áudios e criar legendas")
                row(.network, "wifi", "Rede local", "Conectar servidores seus e enviar por Wi‑Fi")
                if perms.pending {
                    Button { Task { await perms.askAll() } } label: { Text("Permitir tudo").frame(maxWidth: .infinity) }.buttonStyle(.gcpPrimary).disabled(perms.asking)
                }
                if perms.blocked { Button("Abrir Ajustes", systemImage: "gear") { openSettings() } }
            } header: { Text("Permissões") } footer: { Text("O sistema pergunta uma vez para cada item. Arquivos e pastas são liberados quando você os escolhe.") }
            Section {
                step(1, "No app Arquivos, toque e segure uma foto, um vídeo ou um áudio.")
                step(2, "Toque em Obter Informações.")
                step(3, "Em Sempre Abrir com Este App, escolha GCP Explorer.")
            } header: { Text("Abrir mídias sempre neste app") } footer: {
                Text("O app se oferece como padrão ao ser instalado. Se outro app já for o padrão, troque uma vez para cada formato (JPG, HEIC, MP4, MP3…). A opção existe no iOS e iPadOS 26 ou posterior; antes disso, use Compartilhar e escolha o app.")
            }
        }
        .gcpForm().navigationTitle("Permissões e app padrão").navigationBarTitleDisplayMode(.inline)
        .toolbar { if firstRun { ToolbarItem(placement: .confirmationAction) { Button("Concluir") { dismiss() } } } }
        .onChange(of: phase) { if phase == .active { perms.refresh() } }
    }
    private func openSettings() { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } }
    private func step(_ n: Int, _ text: LocalizedStringKey) -> some View {
        Label { Text(text) } icon: { Image(systemName: "\(n).circle.fill").foregroundStyle(p.accent) }
    }
    private func row(_ k: Permissions.Kind, _ icon: String, _ title: LocalizedStringKey, _ why: LocalizedStringKey) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(p.accent).frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) { Text(title); Text(why).font(.footnote).foregroundStyle(p.dim) }
            Spacer(minLength: 8)
            switch perms.status[k] ?? .ask {
            case .ask: Button("Permitir") { Task { await perms.ask(k) } }.buttonStyle(.gcp).disabled(perms.asking)
            case .allowed where k == .network: Button("Rever em Ajustes") { openSettings() }.font(.footnote)
            case .allowed: Label("Permitido", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.footnote)
            case .partial: Button("Só algumas") { openSettings() }.buttonStyle(.gcp)
            case .denied: Button("Negado") { openSettings() }.buttonStyle(.gcp)
            }
        }.frame(minHeight: 44)
    }
}
