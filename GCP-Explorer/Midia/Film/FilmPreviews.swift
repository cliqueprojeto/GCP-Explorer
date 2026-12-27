import CoreImage
import SwiftUI

/// Amostras pintadas pelo próprio motor do filme (transições, textos, elementos, visuais).
actor FilmPreviews {
    enum Sample: Hashable { case transition(String), text(String), title(String), frame(String), shape(String), cursor(String), social(String), icon(String), look(String), background(String) }
    static let shared = FilmPreviews()
    private var done: [Sample: UIImage] = [:]
    private let size = CGSize(width: 240, height: 135)
    private lazy var renderer = FilmRenderer(size: size)
    private lazy var a: CIImage = self.scene(["#1b4d8f", "#7fd1ff"], "A")
    private lazy var b: CIImage = self.scene(["#8f2a1b", "#ffcf6b"], "B")

    private func scene(_ c: [String], _ t: String) -> CIImage {
        renderer.paint { x in
            x.linear(.zero, CGPoint(x: x.width, y: x.height), [(0, c[0]), (1, c[1])])
            if !t.isEmpty { x.fill("rgba(255,255,255,.9)"); x.font("sans", x.height * 0.5, weight: 900); x.align(.center); x.text(t, x.width / 2, x.height / 2) }
        } ?? CIImage.empty()
    }
    private func over(_ o: FilmOverlay, _ base: CIImage) -> CIImage { var o = o; o.start = 0; o.len = 5; return renderer.overlays([o], at: 1.7, over: base) }

    func image(_ s: Sample) -> UIImage? {
        if let i = done[s] { return i }
        let plain = scene(["#27303f", "#4b5a75"], "")
        let out: CIImage
        switch s {
        case .transition(let id): out = id == "none" ? a.cropped(to: CGRect(x: 0, y: 0, width: 120, height: 135)).composited(over: b) : renderer.transition(id, a, b, 0.42)
        case .text(let id):
            var o = FilmCatalog.text(id)
            if !["breaking", "ticker", "comic"].contains(id) { o.size *= id == "caption" || id == "location" || id == "date" ? 2 : 1.6 }
            o.x = 0.5; o.y = 0.5
            if id == "ticker" { o.size *= 2.4 }
            out = over(o, plain)
        case .title(let id):
            let img = renderer.paint { x in
                FilmOverlayDraw.titleBackground(x, "night", 1)
                FilmOverlayDraw.clipText(x, FilmText(text: L("Seu título aqui"), sub: id == "credits" ? "Ana · João" : "", style: id, pos: "center"), font: "sans", accent: "#8b9cff", light: false, local: 1.7, length: 3.5)
            }
            out = img ?? plain
        case .frame(let id): out = over(FilmCatalog.frame(id), a)
        case .shape(let id): var o = FilmCatalog.shape(id); o.w = 0.5; o.h = id == "line" || id == "arrow" ? 0.1 : 0.55; o.stroke = 0.03; out = over(o, id == "blur" || id == "pixelate" || id == "spotlight" ? a : plain)
        case .cursor(let id): var o = FilmCatalog.cursor(id); o.size = 0.4; o.kf = []; o.x = 0.45; o.y = 0.4; out = over(o, plain)
        case .social(let id): out = over(FilmCatalog.make(.social) { $0.social = id; $0.y = 0.5; $0.size = 0.22; $0.loop = "none" }, plain)
        case .icon(let id): out = over(FilmCatalog.make(.icon) { $0.icon = id; $0.size = 0.62 }, plain)
        case .background(let id): out = renderer.paint { FilmOverlayDraw.titleBackground($0, id, 1) } ?? plain
        case .look(let id):
            var p = FilmProject()
            p.look = id
            var c = FilmClip(mediaID: UUID(), name: "", duration: 1, end: 1)
            c.fit = "cover"; p.clips = [c]
            let img = scene(["#d98a4e", "#3f7fb8"], "")
            out = renderer.frame(FilmScene(p), at: 0.5) { _ in img }
        }
        guard let cg = FilmRenderer.context.createCGImage(out, from: CGRect(origin: .zero, size: size), format: .BGRA8, colorSpace: FilmColor.space) else { return nil }
        let i = UIImage(cgImage: cg)
        done[s] = i
        return i
    }
}

struct FilmSample: View {
    let sample: FilmPreviews.Sample
    @State private var image: UIImage?
    @Environment(\.palette) private var palette
    var body: some View {
        ZStack {
            palette.surface
            if let image { Image(uiImage: image).resizable().scaledToFill() }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: sample) { image = await FilmPreviews.shared.image(sample) }
        .accessibilityHidden(true)
    }
}

/// Miniatura de um item da biblioteca.
struct FilmMediaThumb: View {
    let item: MediaItem?
    let library: MediaLibrary
    @State private var image: UIImage?
    @Environment(\.palette) private var palette
    var body: some View {
        palette.surface
        .aspectRatio(16 / 9, contentMode: .fit)
        .overlay {
            if let image { Image(uiImage: image).resizable().scaledToFill() } else { Image(systemName: item?.kind.icon ?? "film").foregroundStyle(palette.dim) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: item?.id) {
            guard let item, item.kind != .audio else { image = nil; return }
            image = await FilmStrips.shared.load(library.file(for: item), video: item.kind == .video)
        }
        .accessibilityHidden(true)
    }
}
