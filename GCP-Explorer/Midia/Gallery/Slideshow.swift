import AVKit
import SwiftUI

struct SlideshowView: View {
    let items: [MediaItem]
    @ObservedObject var library: MediaLibrary
    @State var index: Int
    @AppStorage("slides.transition") private var transition = "fade"
    @AppStorage("slides.interval") private var interval = 5
    @AppStorage("slides.loop") private var loop = true
    @AppStorage("slides.shuffle") private var shuffle = false
    @State private var playing = true
    @State private var chrome = true
    @State private var active = "fade"
    @State private var order: [Int] = []
    @State private var pos = 0
    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var tick = 0
    @State private var zoom = false
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    static let transitions = ["fade", "slide", "push", "zoom", "kenburns", "dissolve", "flip", "wipe", "circle", "cube", "none", "random"]
    static let names = ["fade": "Esmaecer", "slide": "Deslizar", "push": "Empurrar", "zoom": "Zoom", "kenburns": "Ken Burns", "dissolve": "Dissolver", "flip": "Virar", "wipe": "Cortina", "circle": "Círculo", "cube": "Cubo", "none": "Sem transição", "random": "Aleatória"]

    init(items: [MediaItem], start: Int, library: MediaLibrary) { self.items = items; self.library = library; _index = State(initialValue: min(max(0, start), max(0, items.count - 1))) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            ZStack {
                if let player { VideoPlayer(player: player).id("v\(tick)").transition(.opacity) } else if let image {
                    Image(uiImage: image).resizable().scaledToFit().scaleEffect(active == "kenburns" ? (zoom ? 1.14 : 1.0) : 1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).id(tick).transition(Self.make(active))
                }
            }.ignoresSafeArea()
            Color.clear.contentShape(Rectangle()).onTapGesture { withAnimation { chrome.toggle() } }
                .gesture(DragGesture(minimumDistance: 30).onEnded { v in go(v.translation.width < 0 ? 1 : -1) }).allowsHitTesting(player == nil)
            if chrome { controls }
        }
        .statusBarHidden().persistentSystemOverlays(.hidden)
        .focusable().focusEffectDisabled().focused($focused)
        .onKeyPress(.space) { playing.toggle(); return .handled }
        .onKeyPress(.leftArrow) { go(-1); return .handled }.onKeyPress(.rightArrow) { go(1); return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
        .onAppear { focused = true; reorder(); UIApplication.shared.isIdleTimerDisabled = true; Task { await show() } }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false; player?.pause() }
        .onChange(of: shuffle) { reorder() }
        .task(id: "\(tick)-\(playing)-\(interval)") {
            guard playing, image != nil || player != nil else { return }
            var wait = Double(interval)
            if let i = player?.currentItem { wait = max(1, ((try? await i.asset.load(.duration).seconds) ?? wait) - i.currentTime().seconds) }
            try? await Task.sleep(for: .seconds(wait))
            if !Task.isCancelled { go(1) }
        }
        .task(id: chrome) { if chrome { try? await Task.sleep(for: .seconds(4)); if !Task.isCancelled, playing { withAnimation { chrome = false } } } }
    }
    private func reorder() {
        order = Array(items.indices); if shuffle { order.shuffle() }
        pos = order.firstIndex(of: index) ?? 0
    }
    private func go(_ d: Int) {
        guard !order.isEmpty else { return }
        var n = pos + d
        if n >= order.count { if loop { n = 0 } else { playing = false; return } }
        if n < 0 { n = order.count - 1 }
        pos = n; index = order[n]
        Task { await show() }
    }
    private func show() async {
        guard items.indices.contains(index) else { return }
        let item = items[index], url = library.file(for: item)
        var next: UIImage?, video: AVPlayer?
        if item.kind == .video { video = AVPlayer(url: url) } else { next = await Task.detached { ThumbStore.image(url, max: 2800).map { UIImage(cgImage: $0) } }.value }
        player?.pause()
        active = transition == "random" ? Self.transitions.dropLast(2).filter { $0 != active }.randomElement() ?? "fade" : transition
        zoom = false
        withAnimation(active == "none" ? nil : .easeInOut(duration: 0.8)) { image = next; player = video; tick += 1 }
        video?.play()
        if active == "kenburns" { withAnimation(.linear(duration: Double(interval) + 1)) { zoom = true } }
    }
    private var controls: some View {
        VStack {
            HStack { Text(items.indices.contains(index) ? items[index].originalName : "").lineLimit(1); Spacer(); Text("\(pos + 1) / \(items.count)").monospacedDigit(); Button("Fechar", systemImage: "xmark") { dismiss() }.frame(width: 44, height: 44) }.padding(.horizontal)
            Spacer()
            HStack(spacing: 14) {
                Button("Anterior", systemImage: "backward.fill") { go(-1) }
                Button(playing ? "Pausar" : "Continuar", systemImage: playing ? "pause.fill" : "play.fill") { playing.toggle() }.font(.title)
                Button("Próxima", systemImage: "forward.fill") { go(1) }
                Menu { Picker("Tempo por foto", selection: $interval) { ForEach([2, 3, 4, 5, 8, 10, 15, 20, 30], id: \.self) { Text("\($0) s").tag($0) } } } label: { Label("\(interval) s", systemImage: "timer").labelStyle(.titleAndIcon) }
                Menu { Picker("Transição", selection: $transition) { ForEach(Self.transitions, id: \.self) { Text(L(Self.names[$0] ?? $0)).tag($0) } } } label: { Image(systemName: "wand.and.rays") }.accessibilityLabel("Transição")
                Button("Repetir", systemImage: "repeat") { loop.toggle() }.opacity(loop ? 1 : 0.4)
                Button("Ordem aleatória", systemImage: "shuffle") { shuffle.toggle() }.opacity(shuffle ? 1 : 0.4)
            }.font(.title3).padding(14).background(.ultraThinMaterial, in: Capsule())
        }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.white).padding(.vertical)
    }
    static func make(_ t: String) -> AnyTransition {
        switch t {
        case "slide": .asymmetric(insertion: .move(edge: .trailing), removal: .opacity)
        case "push": .push(from: .trailing)
        case "zoom": .asymmetric(insertion: .scale(scale: 0.6).combined(with: .opacity), removal: .scale(scale: 1.5).combined(with: .opacity))
        case "dissolve": .modifier(active: BlurFade(v: 1), identity: BlurFade(v: 0))
        case "flip": .asymmetric(insertion: .modifier(active: Spin(a: 90, anchor: .center), identity: Spin(a: 0, anchor: .center)), removal: .modifier(active: Spin(a: -90, anchor: .center), identity: Spin(a: 0, anchor: .center)))
        case "cube": .asymmetric(insertion: .modifier(active: Spin(a: 90, anchor: .leading), identity: Spin(a: 0, anchor: .leading)).combined(with: .move(edge: .trailing)), removal: .modifier(active: Spin(a: -90, anchor: .trailing), identity: Spin(a: 0, anchor: .trailing)).combined(with: .move(edge: .leading)))
        case "wipe": .asymmetric(insertion: .modifier(active: WipeMask(v: 0, circle: false), identity: WipeMask(v: 1, circle: false)), removal: .opacity)
        case "circle": .asymmetric(insertion: .modifier(active: WipeMask(v: 0, circle: true), identity: WipeMask(v: 1, circle: true)), removal: .opacity)
        case "none": .identity
        default: .opacity
        }
    }
    private struct BlurFade: ViewModifier { let v: Double; func body(content: Content) -> some View { content.blur(radius: v * 24).opacity(1 - v) } }
    private struct Spin: ViewModifier { let a: Double; let anchor: UnitPoint; func body(content: Content) -> some View { content.rotation3DEffect(.degrees(a), axis: (0, 1, 0), anchor: anchor, perspective: 0.5) } }
    private struct WipeMask: ViewModifier {
        let v: Double, circle: Bool
        func body(content: Content) -> some View {
            content.mask { GeometryReader { g in
                if circle { let s = hypot(g.size.width, g.size.height) * v; Circle().frame(width: s, height: s).position(x: g.size.width / 2, y: g.size.height / 2) } else { Rectangle().frame(width: g.size.width * v) }
            } }
        }
    }
}
