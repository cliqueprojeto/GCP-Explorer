import Photos
import SwiftUI

struct FilmExportView: View {
    @ObservedObject var editor: FilmEditor
    @ObservedObject var library: MediaLibrary
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var o = FilmExportOptions()
    @State private var name = ""
    @State private var progress: Double?
    @State private var task: Task<Void, Never>?
    @State private var result: URL?
    @State private var started = Date()
    @State private var failure: String?
    @State private var share: SharePayload?
    @State private var photos = ""
    private let canHEVC = FilmExportOptions.available(.hevc), canProRes = FilmExportOptions.available(.prores)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let result { finished(result) } else if let progress { working(progress) } else { options }
                }.padding()
            }
            .background(palette.background)
            .navigationTitle("Exportar filme").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() }.disabled(progress != nil) } }
        }
        .interactiveDismissDisabled(progress != nil)
        .onAppear { if name.isEmpty { name = editor.displayName } }
        .sheet(item: $share) { ShareSheet(items: $0.urls) }
        // o iPadOS suspende o codificador quando o app sai da tela
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            if progress != nil { task?.cancel(); failure = L("A exportação parou porque o app saiu da tela. Mantenha o app aberto até terminar.") }
        }
    }

    @ViewBuilder private var options: some View {
        let size = o.size(editor.project.format)
        if let failure { Label(failure, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.red) }
        TextField("Nome do arquivo", text: $name).padding(10).background(palette.deep, in: RoundedRectangle(cornerRadius: 8))
        title("Tipo de arquivo")
        ChoiceChips(options: [(FilmExportOptions.Container.mp4, "MP4 (universal)"), (.mov, "MOV"), (.gif, "GIF")], selection: $o.container)
        if o.container != .gif {
            title("Codec")
            ChoiceChips(options: [(FilmExportOptions.Codec.h264, "H.264")] + (canHEVC ? [(.hevc, "HEVC")] : []) + (canProRes && o.container == .mov ? [(.prores, "ProRes 422")] : []), selection: $o.codec)
            title("Resolução")
            ChoiceChips(options: [(720, "720p"), (1080, "1080p"), (1440, "1440p"), (2160, "4K")], selection: $o.base)
            title("Quadros por segundo")
            ChoiceChips(options: [(24, "24"), (30, "30"), (60, "60")], selection: $o.fps)
            if o.codec != .prores { title("Qualidade"); ChoiceChips(options: [(FilmExportOptions.Quality.high, "Máxima"), (.medium, "Alta"), (.low, "Normal")], selection: $o.quality) }
            Toggle("Com som", isOn: $o.withAudio)
        } else { FilmHint("GIF em repetição, sem som, até 60 segundos.") }
        Text("\(Int(size.width)) × \(Int(size.height)) · \(FilmMath.time(editor.total)) · ≈ \(ByteCountFormatter.string(fromByteCount: o.estimatedBytes(editor.project), countStyle: .file))").font(.footnote).foregroundStyle(palette.dim)
        if o.effectiveCodec(size) != o.codec { FilmHint("Nesta resolução o vídeo sai em HEVC, porque o H.264 não chega a este tamanho.") }
        Button(action: go) { Label("Exportar", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }.buttonStyle(.gcpPrimary)
            .onChange(of: o.container) { _, c in if c != .mov, o.codec == .prores { o.codec = .h264 } }
    }
    private func title(_ s: String) -> some View { Text(L(s)).font(.subheadline.weight(.medium)) }
    private func working(_ p: Double) -> some View {
        VStack(spacing: 14) {
            Text("Gerando o filme…").font(.headline)
            ProgressView(value: p).tint(palette.accent)
            HStack {
                Text("\(Int(p * 100))%").monospacedDigit()
                Spacer()
                if p > 0.04 { let left = Date().timeIntervalSince(started) / p * (1 - p); Text(L("faltam {0}", FilmMath.time(left, decimals: 0))).monospacedDigit() }
            }.font(.footnote).foregroundStyle(palette.dim)
            FilmHint("Mantenha o app aberto até terminar.")
            Button("Cancelar", role: .cancel) { task?.cancel() }.buttonStyle(.gcp)
        }.padding(.top, 30)
    }
    @ViewBuilder private func finished(_ url: URL) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(.green)
            Text("Filme exportado!").font(.headline)
            Text(url.lastPathComponent + " · " + ByteCountFormatter.string(fromByteCount: Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0), countStyle: .file)).font(.footnote).foregroundStyle(palette.dim)
            FilmHint("O filme já está na sua biblioteca.")
            Button { share = SharePayload(urls: [url]) } label: { Label("Compartilhar", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }.buttonStyle(.gcpPrimary)
            Button { Task { await toPhotos(url) } } label: { Label(photos.isEmpty ? L("Salvar no app Fotos") : photos, systemImage: "photo.badge.plus").frame(maxWidth: .infinity) }.buttonStyle(.gcp).disabled(!photos.isEmpty)
            Button("Exportar de novo") { result = nil; photos = "" }.buttonStyle(.gcp)
        }.frame(maxWidth: .infinity).padding(.top, 20)
    }

    private func go() {
        failure = nil; progress = 0; started = Date()
        let project = editor.project, options = o, file = name.trimmingCharacters(in: .whitespaces)
        UIApplication.shared.isIdleTimerDisabled = true
        task = Task {
            defer { progress = nil; UIApplication.shared.isIdleTimerDisabled = false }
            do {
                let url = try await FilmEngine.export(project, library: library, options: options, filename: file.isEmpty ? L("Meu filme") : file) { p in Task { @MainActor in if progress != nil { progress = p } } }
                _ = try library.addExport(url, name: url.lastPathComponent)
                result = url
            } catch is CancellationError { if failure == nil { failure = L("Exportação cancelada") } }
            catch { failure = error.localizedDescription }
        }
    }
    private func toPhotos(_ url: URL) async {
        do {
            guard [.authorized, .limited].contains(await PHPhotoLibrary.requestAuthorization(for: .addOnly)) else { throw FilmFailure.message(L("Permita o acesso às Fotos em Ajustes para salvar o filme.")) }
            let gif = o.container == .gif
            try await PHPhotoLibrary.shared().performChanges { PHAssetCreationRequest.forAsset().addResource(with: gif ? .photo : .video, fileURL: url, options: nil) }
            photos = L("Salvo no app Fotos")
        } catch { library.error = error.localizedDescription }
    }
}
