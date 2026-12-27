import CoreGraphics
import Foundation
import ImageIO
import Photos
import SwiftUI
import UniformTypeIdentifiers

enum PhotoFormat: String, CaseIterable, Identifiable, Codable {
    case jpeg, png, heic, tiff, webp, avif, bmp, gif, ico, svg, pdf
    var id: String { rawValue }
    var ext: String { switch self { case .jpeg: "jpg"; case .tiff: "tif"; default: rawValue } }
    var name: String { switch self { case .jpeg: "JPG"; case .webp: "WebP"; default: rawValue.uppercased() } }
    var hint: String {
        switch self {
        case .jpeg: "fotos, arquivo leve"
        case .png: "sem perdas, transparência"
        case .heic: "leve e com alta qualidade, para aparelhos Apple"
        case .tiff: "impressão e arquivo"
        case .webp: "web, leve e com transparência"
        case .avif: "o mais leve, moderno"
        case .bmp: "sem compressão"
        case .gif: "256 cores"
        case .ico: "ícone"
        case .svg: "imagem dentro de SVG"
        case .pdf: "documento"
        }
    }
    var uti: String? {
        switch self {
        case .jpeg: UTType.jpeg.identifier
        case .png: UTType.png.identifier
        case .heic: UTType.heic.identifier
        case .tiff: UTType.tiff.identifier
        case .webp: UTType.webP.identifier
        case .avif: "public.avif"
        case .bmp: UTType.bmp.identifier
        case .gif: UTType.gif.identifier
        case .ico: UTType.ico.identifier
        case .svg, .pdf: nil
        }
    }
    var alpha: Bool { self != .jpeg && self != .bmp }
    var lossy: Bool { [.jpeg, .heic, .webp, .avif].contains(self) }
    /// Só o que este aparelho sabe gravar.
    static let available: [PhotoFormat] = {
        let ids = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
        return allCases.filter { f in f.uti.map { ids.contains($0) } ?? true }
    }()
}

struct PhotoExportOptions: Codable, Equatable {
    var format = PhotoFormat.jpeg
    var quality = 92.0, scale = 100.0
    var transparent = true
    var background = "#ffffff"
    var suffix = "-editada"
    var metadata = true, stripGPS = true
}

enum PhotoExporter {
    /// Renderiza no tamanho cheio e grava num arquivo temporário.
    static func export(_ state: PhotoState, source: URL, name: String, options o: PhotoExportOptions) async throws -> URL {
        let info = try await PhotoRenderer.work { try PhotoRenderer.info(source) }
        let out = state.develop.geometry.output(info.size), k = max(0.01, o.scale / 100)
        let img = try await PhotoRenderer.render(state, source: source, maxPixel: k >= 1 ? nil : max(out.width, out.height) * k)
        return try await PhotoRenderer.work {
            let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let base = (name as NSString).deletingPathExtension + o.suffix
            let u = dir.appendingPathComponent(base.replacingOccurrences(of: "/", with: "-") + "." + o.format.ext)
            try write(img, to: u, options: o, properties: o.metadata ? metadata(source, stripGPS: o.stripGPS) : [:])
            return u
        }
    }
    /// Dados da câmera do original, sem orientação e miniatura antigas.
    static func metadata(_ url: URL, stripGPS: Bool) -> [CFString: Any] {
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any] else { return [:] }
        var o: [CFString: Any] = [:]
        for k in [kCGImagePropertyExifDictionary, kCGImagePropertyExifAuxDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyTIFFDictionary] { if let v = p[k] { o[k] = v } }
        if !stripGPS, let g = p[kCGImagePropertyGPSDictionary] { o[kCGImagePropertyGPSDictionary] = g }
        if var t = o[kCGImagePropertyTIFFDictionary] as? [CFString: Any] { t[kCGImagePropertyTIFFOrientation] = 1; o[kCGImagePropertyTIFFDictionary] = t }
        if var e = o[kCGImagePropertyExifDictionary] as? [CFString: Any] { e[kCGImagePropertyExifPixelXDimension] = nil; e[kCGImagePropertyExifPixelYDimension] = nil; o[kCGImagePropertyExifDictionary] = e }
        o[kCGImagePropertyOrientation] = 1
        return o
    }
    static func write(_ image: CGImage, to url: URL, options o: PhotoExportOptions, properties: [CFString: Any]) throws {
        let img = o.transparent && o.format.alpha ? image : try flatten(image, o.background)
        switch o.format {
        case .pdf:
            // 300 dpi
            var box = CGRect(x: 0, y: 0, width: CGFloat(img.width) * 72 / 300, height: CGFloat(img.height) * 72 / 300)
            guard let c = CGContext(url as CFURL, mediaBox: &box, nil) else { throw MediaFailure.noExport }
            c.beginPDFPage(nil); c.draw(img, in: box); c.endPDFPage(); c.closePDF()
        case .svg:
            let d = NSMutableData()
            guard let w = CGImageDestinationCreateWithData(d, UTType.png.identifier as CFString, 1, nil) else { throw MediaFailure.noExport }
            CGImageDestinationAddImage(w, img, nil)
            guard CGImageDestinationFinalize(w) else { throw MediaFailure.noExport }
            let t = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(img.width)\" height=\"\(img.height)\" viewBox=\"0 0 \(img.width) \(img.height)\"><image width=\"\(img.width)\" height=\"\(img.height)\" href=\"data:image/png;base64,\((d as Data).base64EncodedString())\"/></svg>"
            try Data(t.utf8).write(to: url)
        case .ico:
            let sizes = [16, 32, 48, 128, 256]
            guard let uti = o.format.uti, let d = CGImageDestinationCreateWithURL(url as CFURL, uti as CFString, sizes.count, nil) else { throw MediaFailure.noExport }
            for s in sizes { CGImageDestinationAddImage(d, try square(img, s), nil) }
            guard CGImageDestinationFinalize(d) else { throw MediaFailure.noExport }
        default:
            guard let uti = o.format.uti, let d = CGImageDestinationCreateWithURL(url as CFURL, uti as CFString, 1, nil) else { throw MediaFailure.noExport }
            var p = properties
            if o.format.lossy { p[kCGImageDestinationLossyCompressionQuality] = o.quality / 100 }
            CGImageDestinationAddImage(d, img, p as CFDictionary)
            guard CGImageDestinationFinalize(d) else { throw MediaFailure.noExport }
        }
    }
    static func flatten(_ i: CGImage, _ hex: String) throws -> CGImage {
        guard let c = CGContext(data: nil, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: 0, space: i.colorSpace ?? PhotoRenderer.srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw MediaFailure.noExport }
        let r = CGRect(x: 0, y: 0, width: i.width, height: i.height), q = DevelopEngine.rgb(hex)
        c.setFillColor(CGColor(srgbRed: q[0], green: q[1], blue: q[2], alpha: 1)); c.fill(r); c.draw(i, in: r)
        guard let o = c.makeImage() else { throw MediaFailure.noExport }
        return o
    }
    private static func square(_ i: CGImage, _ s: Int) throws -> CGImage {
        guard let c = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: 0, space: PhotoRenderer.srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw MediaFailure.noExport }
        c.interpolationQuality = .high
        let k = CGFloat(s) / CGFloat(max(i.width, i.height)), w = CGFloat(i.width) * k, h = CGFloat(i.height) * k
        c.draw(i, in: CGRect(x: (CGFloat(s) - w) / 2, y: (CGFloat(s) - h) / 2, width: w, height: h))
        guard let o = c.makeImage() else { throw MediaFailure.noExport }
        return o
    }
    /// Sem o texto de permissão no Info.plist o sistema encerra o app: melhor não oferecer.
    static var photosAllowed: Bool { Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryAddUsageDescription") != nil }
    static func saveToPhotos(_ url: URL) async throws {
        let s = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard s == .authorized || s == .limited else { throw PhotoExportError.denied }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: url, options: nil)
        }
    }
}
enum PhotoExportError: LocalizedError {
    case denied
    var errorDescription: String? { L("Sem permissão para salvar no Fotos. Libere em Ajustes > Privacidade > Fotos.") }
}

struct PhotoExportSheet: View {
    @ObservedObject var session: EditorSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @AppStorage("photoExport") private var stored = Data()
    @State private var o = PhotoExportOptions()
    @State private var share: SharePayload?
    @State private var file: URL?
    @State private var moving = false
    @State private var animation = false

    private var animated: Bool { LayerRenderer.isAnimated(session.doc.state.layers) || session.doc.item?.isAnimated == true }
    private var pixels: CGSize {
        let c = session.doc.canvasSize, k = o.scale / 100
        return CGSize(width: (c.width * k).rounded(), height: (c.height * k).rounded())
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("Formato") {
                    Picker("Formato", selection: $o.format) { ForEach(PhotoFormat.available) { Text($0.name).tag($0) } }
                    Text(L(o.format.hint)).font(.footnote).foregroundStyle(palette.dim)
                    if o.format.lossy { AdjustSlider("Qualidade", value: $o.quality, range: 10...100, neutral: 92) }
                    AdjustSlider("Escala", value: $o.scale, range: 5...100, neutral: 100, format: { "\(Int($0))%" })
                    LabeledContent("Tamanho") { Text(verbatim: "\(Int(pixels.width)) × \(Int(pixels.height)) px") }
                }
                Section("Fundo") {
                    if o.format.alpha { Toggle("Manter transparência", isOn: $o.transparent) }
                    if !o.format.alpha || !o.transparent { ColorPicker("Cor do fundo", selection: Binding { Color(css: o.background) } set: { o.background = $0.css }, supportsOpacity: false) }
                }
                Section("Arquivo") {
                    LabeledContent("Sufixo") { TextField("Sufixo", text: $o.suffix).multilineTextAlignment(.trailing).autocorrectionDisabled().textInputAutocapitalization(.never) }
                    Toggle("Manter dados da câmera", isOn: $o.metadata)
                    if o.metadata { Toggle("Remover localização (GPS)", isOn: $o.stripGPS) }
                }
                Section {
                    Button(session.library.saveTitle(session.doc.item), systemImage: "photo.on.rectangle") {
                        run { u in _ = try session.library.addExport(u, name: u.lastPathComponent, from: session.doc.item); Busy.shared.say(session.library.savedText(session.doc.item)); dismiss() }
                    }
                    if PhotoExporter.photosAllowed, ![.pdf, .svg, .ico, .bmp].contains(o.format) {
                        Button("Salvar no Fotos", systemImage: "photo.badge.plus") { run { u in try await PhotoExporter.saveToPhotos(u); Busy.shared.say(L("Salvo no Fotos")); dismiss() } }
                    }
                    Button("Salvar em Arquivos", systemImage: "folder") { run { u in file = u; moving = true } }
                    Button("Compartilhar", systemImage: "square.and.arrow.up") { run { u in share = SharePayload(urls: [u]) } }
                    if animated { Button("Exportar animação", systemImage: "film") { animation = true } }
                } footer: { Text("O arquivo original nunca é alterado.") }
            }
            .navigationTitle(Text("Exportar")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } }
        }
        .onAppear {
            if let v = try? JSONDecoder().decode(PhotoExportOptions.self, from: stored) { o = v }
            if !PhotoFormat.available.contains(o.format) { o.format = .jpeg }
            // Recorte sem fundo pede um formato com transparência.
            if session.s.edits.contains(where: { $0.on && $0.kind == .alpha && $0.backdrop == .transparent }), !o.format.alpha { o.format = .png; o.transparent = true }
        }
        .onChange(of: o) { _, v in if let d = try? JSONEncoder().encode(v) { stored = d } }
        .sheet(item: $share) { ShareSheet(items: $0.urls) }
        .sheet(isPresented: $animation) { AnimationExportView(doc: session.doc, library: session.library).themed().busyOverlay() }
        .fileMover(isPresented: $moving, file: file) { r in
            switch r {
            case .success: Busy.shared.say(L("Arquivo salvo")); dismiss()
            case .failure(let e): session.library.error = e.localizedDescription
            }
        }
        .busyOverlay()
    }
    private func run(_ then: @escaping @MainActor (URL) async throws -> Void) {
        let st = session.doc.state, u = session.url, n = session.doc.name, opt = o
        Busy.shared.run("Exportando…") { try await then(try await PhotoExporter.export(st, source: u, name: n, options: opt)) }
    }
}
