import CoreGraphics
import Foundation

// Modelo do editor de filmes: linha do tempo magnética, trilhas de áudio, elementos e marcadores.

enum FrameFormat: String, Codable, CaseIterable, Identifiable {
    case landscape = "16:9", portrait = "9:16", square = "1:1", feed = "4:5", cinema = "21:9"

    var id: Self { self }
    var ratio: CGSize {
        switch self {
        case .landscape: CGSize(width: 16, height: 9)
        case .portrait: CGSize(width: 9, height: 16)
        case .square: CGSize(width: 1, height: 1)
        case .feed: CGSize(width: 4, height: 5)
        case .cinema: CGSize(width: 21, height: 9)
        }
    }
    var size: CGSize { output(1080) }
    /// Tamanho de saída para uma altura-base (720, 1080…), sempre par.
    func output(_ base: CGFloat) -> CGSize {
        func even(_ n: CGFloat) -> CGFloat { max(2, (n / 2).rounded() * 2) }
        let r = ratio
        return r.width >= r.height ? CGSize(width: even(base * r.width / r.height), height: even(base))
            : CGSize(width: even(base), height: even(base * r.height / r.width))
    }
    var label: String {
        switch self {
        case .landscape: "Paisagem (TV, YouTube)"
        case .portrait: "Vertical (Reels, Stories, TikTok, Status)"
        case .square: "Quadrado (feed)"
        case .feed: "Retrato (feed)"
        case .cinema: "Cinema panorâmico"
        }
    }
}

extension KeyedDecodingContainer {
    fileprivate func get<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
    }
    fileprivate func number(_ key: Key, _ fallback: Double, _ range: ClosedRange<Double>) -> Double {
        let v: Double = get(key, fallback)
        return v.isFinite ? min(range.upperBound, max(range.lowerBound, v)) : fallback
    }
}

enum FilmClipKind: String, Codable { case video, photo, title }

struct FilmText: Codable, Equatable {
    var text = ""
    var sub = ""
    var style = "clean"
    var pos = "center"
}

struct FilmTransition: Codable, Equatable {
    var type = "none"
    var dur = 0.8
}

struct FilmTrackPoint: Codable, Equatable { var t, x, y: Double }

struct FilmClip: Codable, Identifiable, Equatable {
    /// Cartelas de título não têm mídia.
    static let noMedia = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    var id = UUID()
    let mediaID: UUID
    let name: String
    /// Duração da mídia de origem (vídeo) ou do clipe (foto e título).
    var duration: Double
    var start: Double = 0
    var end: Double
    var muted = false
    var kind: FilmClipKind = .video
    var speed = 1.0
    var volume = 100.0
    var gate = false
    var look = ""
    var brightness = 0.0, contrast = 0.0, saturation = 0.0
    var kenBurns = false
    var fit = "auto"
    var rotation = 0
    var flipH = false, flipV = false
    var zoom = 1.0, panX = 0.0, panY = 0.0
    var follow = false
    var track: [FilmTrackPoint] = []
    var fadeIn = 0.0, fadeOut = 0.0
    var entry = "none", exit = "none"
    var text: FilmText?
    var background = "night"
    var transition = FilmTransition()

    init(id: UUID = UUID(), mediaID: UUID, name: String, duration: Double, start: Double = 0, end: Double, muted: Bool = false) {
        self.id = id; self.mediaID = mediaID; self.name = name; self.duration = duration
        self.start = start; self.end = end; self.muted = muted
    }
    static func photo(_ item: MediaItem, seconds: Double = 3.5) -> FilmClip {
        var c = FilmClip(mediaID: item.id, name: item.originalName, duration: seconds, end: seconds)
        c.kind = .photo; c.kenBurns = true
        return c
    }
    static func title(_ text: String, sub: String = "", style: String = "clean", background: String = "night", seconds: Double = 3) -> FilmClip {
        var c = FilmClip(mediaID: noMedia, name: "", duration: seconds, end: seconds)
        c.kind = .title; c.background = background
        c.text = FilmText(text: text, sub: sub, style: style, pos: "center")
        return c
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.get(.id, UUID())
        mediaID = try c.decode(UUID.self, forKey: .mediaID)
        name = c.get(.name, "")
        duration = c.number(.duration, 1, 0...360000)
        start = c.number(.start, 0, 0...360000)
        end = c.number(.end, duration, 0...360000)
        muted = c.get(.muted, false)
        kind = c.get(.kind, .video)
        speed = c.number(.speed, 1, 0.25...4)
        volume = c.number(.volume, 100, 0...200)
        gate = c.get(.gate, false)
        look = c.get(.look, "")
        brightness = c.number(.brightness, 0, -100...100)
        contrast = c.number(.contrast, 0, -100...100)
        saturation = c.number(.saturation, 0, -100...100)
        kenBurns = c.get(.kenBurns, false)
        fit = c.get(.fit, "auto")
        rotation = c.get(.rotation, 0)
        flipH = c.get(.flipH, false); flipV = c.get(.flipV, false)
        zoom = c.number(.zoom, 1, 0.1...10)
        panX = c.number(.panX, 0, -2...2); panY = c.number(.panY, 0, -2...2)
        follow = c.get(.follow, false)
        track = c.get(.track, [])
        fadeIn = c.number(.fadeIn, 0, 0...60); fadeOut = c.number(.fadeOut, 0, 0...60)
        entry = c.get(.entry, "none"); exit = c.get(.exit, "none")
        text = c.get(.text, nil)
        background = c.get(.background, "night")
        transition = c.get(.transition, FilmTransition())
    }

    var length: Double {
        kind == .video ? max(0.1, (end - start) / max(0.25, speed)) : max(0.3, end - start)
    }
    /// Tempo no arquivo de origem para um tempo local do clipe.
    func sourceTime(_ local: Double) -> Double { min(max(0, start + local * speed), max(0, duration - 0.03)) }
}

enum FilmAudioKind: String, Codable { case music, voice, sfx }

struct FilmAudio: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: FilmAudioKind = .music
    var mediaID: UUID?
    /// Som sintetizado no aparelho: "sfx:pop" ou "bed:news:32".
    var sound: String?
    var name = ""
    var duration = 0.0
    var start = 0.0
    var offset = 0.0
    var length = 0.0
    var volume = 80.0
    var fadeIn = 1.5, fadeOut = 2.5
    var gate = false

    init(kind: FilmAudioKind, mediaID: UUID? = nil, sound: String? = nil, name: String, duration: Double, start: Double = 0) {
        self.kind = kind; self.mediaID = mediaID; self.sound = sound; self.name = name
        self.duration = duration; self.length = duration; self.start = max(0, start)
        volume = kind == .music ? 80 : 100
        fadeIn = kind == .music ? 1.5 : 0
        fadeOut = kind == .music ? 2.5 : 0
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.get(.id, UUID()); kind = c.get(.kind, .music); mediaID = c.get(.mediaID, nil); sound = c.get(.sound, nil)
        name = c.get(.name, "")
        duration = c.number(.duration, 0, 0...360000); start = c.number(.start, 0, 0...360000)
        offset = c.number(.offset, 0, 0...360000); length = c.number(.length, 1, 0.05...360000)
        volume = c.number(.volume, 80, 0...150)
        fadeIn = c.number(.fadeIn, 0, 0...60); fadeOut = c.number(.fadeOut, 0, 0...60)
        gate = c.get(.gate, false)
    }
    var end: Double { start + length }
}

struct FilmMarker: Codable, Equatable, Identifiable {
    var id = UUID()
    var t: Double
    var name: String
    var color: String
    static let colors = ["#ffd60a", "#ff3b30", "#34c759", "#0a84ff", "#bf5af2", "#ff9f0a"]
}

struct FilmKeyframe: Codable, Equatable {
    var t: Double
    var x, y, scale, rot, opacity: Double
}

struct FilmOverlay: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case emoji, icon, social, text, shape, keys, draw, frame, progress, cursor }

    var id = UUID()
    var kind: Kind
    var start = 0.0, len = 4.0
    var x = 0.5, y = 0.5, scale = 1.0, rot = 0.0, opacity = 1.0
    var kf: [FilmKeyframe] = []
    var animIn = "pop", animOut = "fade", loop = "none"
    var inDur = 0.45, outDur = 0.35
    // conteúdo
    var preset = "", style = ""
    var text = "", sub = "", tag = "", text2 = "", text3 = "", s1 = "0", s2 = "0", num = "1", prefix = "", suffix = ""
    var font = "sans", weight = 700.0, size = 0.1
    var color = "#ffffff", accent = "", bg = "", box = ""
    var shadow = false
    var from = 0.0, to = 100.0
    var emoji = "", icon = "", social = "", keys = ""
    var shape = "rect", w = 0.3, h = 0.2, fill = false, stroke = 0.012, amount = 1.0, dim = 1.0, round = false
    var points: [Double] = [], width = 0.012, marker = false
    var frame = ""
    var whole = false, label = false
    var cursor = "arrow", click = "none", clicks: [Double] = [], halo = false

    init(_ kind: Kind) { self.kind = kind }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(Kind.self, forKey: .kind)
        let d = FilmOverlay(kind)
        id = c.get(.id, d.id)
        start = c.number(.start, 0, 0...360000); len = c.number(.len, 4, 0.05...360000)
        x = c.number(.x, d.x, -5...5); y = c.number(.y, d.y, -5...5); scale = c.number(.scale, 1, 0.01...50)
        rot = c.number(.rot, 0, -36000...36000); opacity = c.number(.opacity, 1, 0...1)
        kf = c.get(.kf, [])
        animIn = c.get(.animIn, d.animIn); animOut = c.get(.animOut, d.animOut); loop = c.get(.loop, d.loop)
        inDur = c.number(.inDur, d.inDur, 0...30); outDur = c.number(.outDur, d.outDur, 0...30)
        preset = c.get(.preset, ""); style = c.get(.style, "")
        text = c.get(.text, ""); sub = c.get(.sub, ""); tag = c.get(.tag, ""); text2 = c.get(.text2, ""); text3 = c.get(.text3, "")
        s1 = c.get(.s1, "0"); s2 = c.get(.s2, "0"); num = c.get(.num, "1"); prefix = c.get(.prefix, ""); suffix = c.get(.suffix, "")
        font = c.get(.font, "sans"); weight = c.number(.weight, 700, 100...900); size = c.number(.size, 0.1, 0.001...3)
        color = c.get(.color, d.color); accent = c.get(.accent, ""); bg = c.get(.bg, ""); box = c.get(.box, "")
        shadow = c.get(.shadow, false)
        from = c.number(.from, 0, -1e9...1e9); to = c.number(.to, 100, -1e9...1e9)
        emoji = c.get(.emoji, ""); icon = c.get(.icon, ""); social = c.get(.social, ""); keys = c.get(.keys, "")
        shape = c.get(.shape, "rect"); w = c.number(.w, 0.3, 0.001...5); h = c.number(.h, 0.2, 0.001...5)
        fill = c.get(.fill, false); stroke = c.number(.stroke, 0.012, 0...1); amount = c.number(.amount, 1, 0...20)
        dim = c.number(.dim, 1, 0...2); round = c.get(.round, false)
        points = c.get(.points, []); width = c.number(.width, 0.012, 0...1); marker = c.get(.marker, false)
        frame = c.get(.frame, ""); whole = c.get(.whole, false); label = c.get(.label, false)
        cursor = c.get(.cursor, "arrow"); click = c.get(.click, "none"); clicks = c.get(.clicks, []); halo = c.get(.halo, false)
    }
    var end: Double { start + len }

    func values(at local: Double) -> FilmKeyframe {
        var v = FilmKeyframe(t: local, x: x, y: y, scale: scale, rot: rot, opacity: opacity)
        guard let first = kf.first, let last = kf.last else { return v }
        if local <= first.t { v = first } else if local >= last.t { v = last } else {
            for i in 0..<(kf.count - 1) where local >= kf[i].t && local <= kf[i + 1].t {
                let a = kf[i], b = kf[i + 1]
                let e = FilmMath.easeInOut((local - a.t) / max(1e-6, b.t - a.t))
                v = FilmKeyframe(t: local, x: a.x + (b.x - a.x) * e, y: a.y + (b.y - a.y) * e, scale: a.scale + (b.scale - a.scale) * e,
                                 rot: a.rot + (b.rot - a.rot) * e, opacity: a.opacity + (b.opacity - a.opacity) * e)
                break
            }
        }
        v.t = local
        return v
    }
    /// Grava (ou atualiza) um quadro-chave no tempo local.
    mutating func setKeyframe(_ local: Double, _ change: (inout FilmKeyframe) -> Void) {
        let t = (local * 100).rounded() / 100
        if kf.isEmpty, t > 0.05 { kf.append(FilmKeyframe(t: 0, x: x, y: y, scale: scale, rot: rot, opacity: opacity)) }
        var k = values(at: t)
        k.t = t
        change(&k)
        if let i = kf.firstIndex(where: { abs($0.t - t) < 0.08 }) { kf[i] = k } else { kf.append(k) }
        kf.sort { $0.t < $1.t }
    }
    /// Move, redimensiona ou gira no tempo local. Com animação ligada, grava um quadro-chave;
    /// no começo do elemento só muda a posição inicial, como no computador.
    mutating func transform(at local: Double, auto: Bool, _ change: (inout FilmKeyframe) -> Void) {
        let t = min(max(0, local), len)
        if !kf.isEmpty || (auto && t > 0.05) { setKeyframe(t, change); return }
        var k = values(at: 0)
        change(&k); settle(k)
    }
    private mutating func settle(_ k: FilmKeyframe) { x = k.x; y = k.y; scale = k.scale; rot = k.rot; opacity = k.opacity }
    func keyframe(near local: Double) -> Int? { kf.indices.filter { abs(kf[$0].t - local) < 0.08 }.min { abs(kf[$0].t - local) < abs(kf[$1].t - local) } }
    /// Um quadro-chave sozinho não anima nada: vira a posição fixa.
    mutating func removeKeyframe(_ i: Int) {
        guard kf.indices.contains(i) else { return }
        let old = kf.remove(at: i)
        if kf.count < 2 { settle(kf.first ?? old); kf = [] }
    }
    /// Muda o instante de um quadro-chave sem passar dos vizinhos.
    mutating func moveKeyframe(_ i: Int, to t: Double) {
        guard kf.indices.contains(i) else { return }
        let low = i > 0 ? kf[i - 1].t + 0.1 : 0, high = i + 1 < kf.count ? kf[i + 1].t - 0.1 : len
        if high > low { kf[i].t = min(high, max(low, t)) }
    }
    /// Novo começo com o fim no lugar: os quadros-chave continuam no mesmo instante do filme.
    func startingAt(_ t: Double) -> FilmOverlay {
        var o = self
        let d = t - start
        o.start = t; o.len = end - t; o.whole = false
        guard !kf.isEmpty else { return o }
        if d > 0 {
            var first = values(at: d); first.t = 0
            o.kf = [first] + kf.filter { $0.t > d + 0.08 }
            for i in o.kf.indices.dropFirst() { o.kf[i].t -= d }
        } else { for i in o.kf.indices { o.kf[i].t -= d } }
        return o
    }
}

struct FilmProject: Codable, Equatable {
    var id = UUID()
    var name = ""
    var modified = Date(timeIntervalSinceReferenceDate: 0)
    var clips: [FilmClip] = []
    var format: FrameFormat = .landscape
    /// Primeira música do filme (mantida para a biblioteca saber que a mídia está em uso).
    var soundtrack: UUID?
    var soundtrackVolume: Float = 0.35
    var theme = "simple"
    var look = "none"
    var letterbox = false
    var vignette = 0.0, grain = 0.0
    var font = "sans"
    var audio: [FilmAudio] = []
    var overlays: [FilmOverlay] = []
    var markers: [FilmMarker] = []
    var duck = true
    var duckLevel = 0.25
    var master = 100.0

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.get(.id, UUID()); name = c.get(.name, ""); modified = c.get(.modified, Date(timeIntervalSinceReferenceDate: 0))
        clips = try c.decodeIfPresent([FilmClip].self, forKey: .clips) ?? []
        format = c.get(.format, .landscape)
        soundtrack = c.get(.soundtrack, nil)
        soundtrackVolume = c.get(.soundtrackVolume, 0.35)
        theme = c.get(.theme, "simple"); look = c.get(.look, "none"); letterbox = c.get(.letterbox, false)
        vignette = c.number(.vignette, 0, 0...1); grain = c.number(.grain, 0, 0...1); font = c.get(.font, "sans")
        audio = c.get(.audio, []); overlays = c.get(.overlays, []); markers = c.get(.markers, [])
        duck = c.get(.duck, true); duckLevel = c.number(.duckLevel, 0.25, 0.05...0.9); master = c.number(.master, 100, 0...150)
    }

    // MARK: Linha do tempo

    struct Slot {
        let index: Int
        let clip: FilmClip
        let start, end: Double
        let transIn, transOut: Double
        var length: Double { end - start }
        var visibleStart: Double { start + transIn / 2 }
        var visibleEnd: Double { end - transOut / 2 }
    }

    /// Duração efetiva da transição entre o clipe i e o seguinte.
    func transitionLength(after i: Int) -> Double {
        guard i >= 0, i + 1 < clips.count, clips[i].transition.type != "none" else { return 0 }
        return min(max(0, clips[i].transition.dur), min(clips[i].length, clips[i + 1].length) * 0.45)
    }
    func layout() -> [Slot] {
        var out: [Slot] = [], t = 0.0, previous = 0.0
        out.reserveCapacity(clips.count)
        for (i, c) in clips.enumerated() {
            let len = c.length, td = transitionLength(after: i)
            out.append(Slot(index: i, clip: c, start: t, end: t + len, transIn: previous, transOut: td))
            t += len - td
            previous = td
        }
        return out
    }
    var total: Double { layout().last?.end ?? 0 }

    static func clipIndex(at t: Double, _ slots: [Slot]) -> Int? {
        if let s = slots.first(where: { t >= $0.visibleStart && t < $0.visibleEnd }) { return s.index }
        guard let last = slots.last else { return nil }
        return t >= last.visibleEnd ? last.index : 0
    }

    /// Divide o clipe sob a agulha e devolve o índice do novo.
    mutating func split(at t: Double) -> Int? {
        let slots = layout()
        guard let i = Self.clipIndex(at: t, slots) else { return nil }
        let s = slots[i], local = t - s.start
        guard local >= 0.1, s.length - local >= 0.1 else { return nil }
        var a = clips[i], b = clips[i]
        b.id = UUID()
        let cut = a.start + local * (a.kind == .video ? a.speed : 1)
        a.end = cut; b.start = cut
        a.transition = FilmTransition(type: "none", dur: a.transition.dur)
        a.fadeOut = 0; a.exit = "none"; b.fadeIn = 0; b.entry = "none"
        clips[i] = a
        clips.insert(b, at: i + 1)
        return i + 1
    }

    /// Apara a borda de um clipe; `delta` em segundos da linha do tempo, a partir do clipe original.
    static func trimmed(_ c: FilmClip, start: Bool, by delta: Double) -> FilmClip {
        var c = c
        if c.kind == .video {
            let d = delta * c.speed
            if start { c.start = min(max(0, c.start + d), c.end - 0.1 * c.speed) }
            else { c.end = min(max(c.start + 0.1 * c.speed, c.end + d), c.duration) }
        } else {
            let len = min(max(0.4, c.end - c.start + (start ? -delta : delta)), 600)
            c.start = 0; c.end = len; c.duration = len
        }
        return c
    }

    mutating func fit(_ a: inout FilmAudio) {
        let available = a.duration > 0 ? a.duration - a.offset : .infinity
        a.length = max(0.5, min(available, total - a.start))
    }

    /// Mantém `soundtrack` (formato 0.2.0) e as trilhas novas coerentes.
    mutating func normalize(library: (UUID) -> MediaItem?) {
        if let id = soundtrack, !audio.contains(where: { $0.mediaID == id }), let item = library(id) {
            var a = FilmAudio(kind: .music, mediaID: id, name: item.originalName, duration: 0)
            a.volume = audio.isEmpty ? Double(soundtrackVolume) * 100 : 80
            a.length = max(0.5, total)
            if let i = audio.firstIndex(where: { $0.kind == .music }) { audio[i] = a } else { audio.append(a) }
        }
        soundtrack = audio.first { $0.kind == .music && $0.mediaID != nil }?.mediaID
        if let v = audio.first(where: { $0.mediaID != nil && $0.mediaID == soundtrack })?.volume { soundtrackVolume = Float(v / 100) }
        // a versão 0.2.0 não gravava o tipo do clipe
        for i in clips.indices where clips[i].kind == .video && library(clips[i].mediaID)?.kind == .photo { clips[i].kind = .photo }
        let length = total
        for i in overlays.indices where overlays[i].kind == .progress && overlays[i].whole && length > 0 {
            overlays[i].start = 0; overlays[i].len = length
        }
        for i in clips.indices where clips[i].kind != .video && clips[i].start > 0 {
            let len = clips[i].end - clips[i].start
            clips[i].start = 0; clips[i].end = len; clips[i].duration = len
        }
    }

    // MARK: Ganhos (0…2)

    struct AudioContext { var voice = false, clipAudio = false; var speech: Double?; var activity: Double? }

    func gain(of a: FilmAudio, at t: Double, _ ctx: AudioContext) -> Double {
        let local = t - a.start
        guard local >= 0, local <= a.length else { return 0 }
        var g = a.volume / 100
        if a.fadeIn > 0, local < a.fadeIn { g *= local / a.fadeIn }
        if a.fadeOut > 0, a.length - local < a.fadeOut { g *= (a.length - local) / a.fadeOut }
        if a.kind == .music, duck {
            let level = min(0.9, max(0.05, duckLevel))
            if let speech = ctx.speech { g *= 1 - (1 - level) * min(1, max(0, speech)) }
            else if ctx.voice { g *= level }
            else if ctx.clipAudio { g *= min(1, level * 1.6) }
        }
        if a.gate, let activity = ctx.activity { g *= min(1, max(0, activity * 1.2)) }
        return max(0, g) * master / 100
    }
    func gain(of s: Slot, at t: Double, activity: Double?) -> Double {
        let c = s.clip, local = t - s.start
        guard c.kind == .video, !c.muted, local >= 0, local <= s.length else { return 0 }
        var g = c.volume / 100
        if s.transIn > 0, local < s.transIn { g *= local / s.transIn }
        if s.transOut > 0, s.length - local < s.transOut { g *= (s.length - local) / s.transOut }
        if c.fadeIn > 0, local < c.fadeIn { g *= local / c.fadeIn }
        if c.fadeOut > 0, s.length - local < c.fadeOut { g *= (s.length - local) / c.fadeOut }
        if c.gate, let activity { g *= min(1, max(0, activity * 1.2)) }
        return min(2, max(0, g)) * master / 100
    }

    mutating func apply(theme id: String) {
        guard let th = FilmTheme.all.first(where: { $0.id == id }) else { return }
        theme = id; look = th.look; letterbox = th.letterbox; vignette = th.vignette; grain = th.grain; font = th.font
        for i in clips.indices {
            clips[i].transition = FilmTransition(type: th.mix.isEmpty ? th.transition : th.mix[i % th.mix.count], dur: th.dur)
            if clips[i].kind == .title {
                clips[i].background = th.background
                if clips[i].text?.style != "credits" { clips[i].text?.style = th.title }
            } else { clips[i].text?.style = th.title }
        }
    }
}

enum FilmMath {
    static func clamp(_ v: Double, _ a: Double = 0, _ b: Double = 1) -> Double { min(b, max(a, v)) }
    static func ease(_ p: Double) -> Double { p < 0.5 ? 2 * p * p : 1 - pow(-2 * p + 2, 2) / 2 }
    static func easeInOut(_ t: Double) -> Double { t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2 }
    static func easeOutBack(_ t: Double) -> Double { 1 + 2.70158 * pow(t - 1, 3) + 1.70158 * pow(t - 1, 2) }
    static func easeOutElastic(_ t: Double) -> Double { t <= 0 || t >= 1 ? t : pow(2, -10 * t) * sin((t * 10 - 0.75) * (.pi * 2 / 3)) + 1 }
    static func rnd(_ i: Double) -> Double { let s = sin(i * 12.9898) * 43758.5453; return s - s.rounded(.down) }
    static func time(_ s: Double, decimals: Int = 1) -> String {
        let v = max(0, s.isFinite ? s : 0), m = Int(v / 60)
        return String(format: "%02d:%0\(decimals == 0 ? 2 : 3 + decimals).\(decimals)f", m, v - Double(m) * 60)
    }
    static func timecode(_ s: Double, fps: Double = 30) -> String {
        let f = Int((max(0, s) * fps + 0.001).rounded(.down)), r = Int(fps)
        let sec = f / r
        return String(format: "%02d:%02d:%02d:%02d", sec / 3600, sec / 60 % 60, sec % 60, f % r)
    }
}

/// Aparência, transições, títulos e acabamento num toque.
struct FilmTheme: Identifiable {
    let id, name, detail, look, transition: String
    let dur: Double
    let title, background: String
    let letterbox: Bool
    let vignette, grain: Double
    let font, sound: String
    let mix: [String]
    init(_ id: String, _ name: String, _ detail: String, _ look: String, _ transition: String, _ dur: Double, _ title: String, _ background: String,
         _ letterbox: Bool, _ vignette: Double, _ grain: Double, _ font: String, _ sound: String, _ mix: String = "") {
        self.id = id; self.name = name; self.detail = detail; self.look = look; self.transition = transition; self.dur = dur
        self.title = title; self.background = background; self.letterbox = letterbox; self.vignette = vignette; self.grain = grain
        self.font = font; self.sound = sound; self.mix = mix.split(separator: " ").map(String.init)
    }
    static let all: [FilmTheme] = [
        FilmTheme("simple", "Simples", "Limpo e direto", "none", "cross", 0.7, "clean", "night", false, 0, 0, "sans", "pop"),
        FilmTheme("cinema", "Cinema", "Faixas pretas, cor de filme", "cinema", "cross", 1.1, "cinema", "black", true, 0.35, 0.12, "serif", "epic"),
        FilmTheme("memories", "Memórias", "Tons quentes e granulação", "retro", "cross", 1.2, "typewriter", "gold", false, 0.45, 0.22, "mono", "lofi"),
        FilmTheme("travel", "Viagem", "Cores vivas e ritmo", "vivid", "push", 0.6, "bold", "ocean", false, 0.15, 0, "sans", "travel", "push whip slide zoom"),
        FilmTheme("party", "Festa", "Neon e cortes rápidos", "neon", "zoom", 0.4, "neon", "berry", false, 0.2, 0, "sans", "pop", "zoom flash glitch spin"),
        FilmTheme("classic", "Clássico P&B", "Preto e branco atemporal", "bw", "black", 0.9, "cinema", "black", true, 0.5, 0.3, "serif", "documentary"),
        FilmTheme("minimal", "Minimal", "Leve, frio e elegante", "cool", "wipe", 0.5, "minimal", "white", false, 0, 0, "sans", "ambient"),
        FilmTheme("wedding", "Casamento", "Suave, romântico e luminoso", "dream", "cross", 1.3, "cinema", "sunset", false, 0.3, 0.05, "serif", "romantic", "cross leak heart cross"),
        FilmTheme("sports", "Esportes", "Cortes rápidos e energia", "vivid", "whip", 0.35, "bold", "berry", false, 0.1, 0, "sans", "sports", "whip zoomBlur flash shake"),
        FilmTheme("documentary", "Documentário", "Sóbrio, legendas de nome", "teal", "cross", 1, "lower", "black", true, 0.25, 0.08, "serif", "documentary"),
        FilmTheme("nature", "Natureza", "Calmo e quente", "warm", "cross", 1.4, "minimal", "forest", false, 0.2, 0.04, "sans", "ambient", "cross blur dissolve"),
        FilmTheme("kids", "Infantil", "Colorido e divertido", "vivid", "heart", 0.6, "bold", "sunset", false, 0, 0, "round", "cartoon", "heart star circle slideUp"),
        FilmTheme("vintage", "Vintage", "Filme antigo, sépia", "sepia", "burn", 0.9, "typewriter", "gold", false, 0.5, 0.35, "mono", "lofi"),
        FilmTheme("social", "Redes sociais", "Ritmo de Reels e vlogs", "vivid", "zoom", 0.3, "neon", "berry", false, 0.1, 0, "sans", "pop", "zoom whip glitch slideUp pushUp"),
        FilmTheme("epic", "Épico", "Trailer de cinema", "drama", "black", 1, "cinema", "black", true, 0.4, 0.15, "serif", "epic", "black flash zoomBlur"),
        FilmTheme("horror", "Terror", "Sombrio, falhas e sustos", "drama", "glitch", 0.6, "typewriter", "black", true, 0.6, 0.3, "mono", "horror", "glitch black flash shake"),
        FilmTheme("corporate", "Corporativo", "Limpo e profissional", "cool", "slide", 0.6, "lower", "ocean", false, 0, 0, "sans", "corporate", "slide push wipe"),
    ]
    static func named(_ id: String) -> FilmTheme { all.first { $0.id == id } ?? all[0] }
}

/// Nomes mostrados na interface (os mesmos do computador).
enum FilmNames {
    typealias Table = [(String, String)]
    static func label(_ id: String, in table: Table) -> String { L(table.first { $0.0 == id }?.1 ?? id) }

    static let transitionGroups: [(name: String, items: Table)] = [
        ("Básicas", [("none", "Corte seco"), ("cross", "Dissolver"), ("black", "Fade preto"), ("white", "Flash branco"), ("flash", "Flash"), ("blur", "Desfoque")]),
        ("Movimento", [("slide", "Deslizar"), ("slideR", "Deslizar →"), ("slideUp", "Deslizar ↑"), ("slideDown", "Deslizar ↓"), ("push", "Empurrar"), ("pushR", "Empurrar →"), ("pushUp", "Empurrar ↑"), ("pushDown", "Empurrar ↓"), ("whip", "Chicote")]),
        ("Cortinas e revelações", [("wipe", "Cortina"), ("wipeR", "Cortina →"), ("wipeUp", "Cortina ↑"), ("wipeDown", "Cortina ↓"), ("wipeDiag", "Cortina diagonal"), ("barnH", "Portão horizontal"), ("barnV", "Portão vertical"), ("doors", "Portas"), ("clock", "Relógio"), ("blinds", "Persianas"), ("blindsV", "Persianas verticais"), ("checker", "Xadrez"), ("dissolve", "Dissolver em pontos")]),
        ("Formas", [("circle", "Círculo"), ("iris", "Íris"), ("square", "Quadrado"), ("diamond", "Losango"), ("heart", "Coração"), ("star", "Estrela")]),
        ("Dinâmicas", [("zoom", "Zoom"), ("zoomOut", "Afastar"), ("zoomBlur", "Zoom com desfoque"), ("spin", "Giro"), ("flip", "Virar"), ("cube", "Cubo"), ("shake", "Tremor")]),
        ("Estilizadas", [("glitch", "Falha digital"), ("pixelate", "Pixelizar"), ("burn", "Queimar filme"), ("leak", "Vazamento de luz")]),
    ]
    static let transitions: Table = transitionGroups.flatMap(\.items)
    static let looks: Table = [("none", "Original"), ("cinema", "Cinema"), ("teal", "Teal & Orange"), ("warm", "Quente"), ("cool", "Frio"), ("vivid", "Vívido"), ("bw", "P&B"), ("sepia", "Sépia"), ("retro", "Retrô"), ("dream", "Sonho suave"), ("drama", "Dramático"), ("neon", "Neon")]
    static let titleStyles: Table = [("clean", "Clássico"), ("bold", "Impacto"), ("cinema", "Cinema"), ("lower", "Legenda de nome"), ("neon", "Neon"), ("typewriter", "Máquina de escrever"), ("minimal", "Minimalista"), ("credits", "Créditos rolando")]
    static let backgrounds: Table = [("night", "Noite"), ("sunset", "Pôr do sol"), ("ocean", "Oceano"), ("forest", "Floresta"), ("berry", "Frutas"), ("gold", "Dourado"), ("black", "Preto"), ("white", "Branco")]
    static let fonts: Table = [("sans", "Moderna"), ("serif", "Elegante"), ("mono", "Máquina"), ("round", "Leve"), ("hand", "Manuscrita"), ("impact", "Impacto")]
    static let anims: Table = [("none", "Nenhuma"), ("fade", "Esmaecer"), ("pop", "Saltar"), ("slideUp", "Subir"), ("slideDown", "Descer"), ("slideLeft", "Pela direita"), ("slideRight", "Pela esquerda"), ("zoom", "Zoom"), ("bounce", "Quicar"), ("spin", "Girar"), ("drop", "Cair"), ("typewriter", "Máquina de escrever"), ("drawon", "Desenhar"), ("blur", "Desfocar"), ("pulse", "Pulsar"), ("float", "Flutuar"), ("shake", "Tremer"), ("wiggle", "Balançar"), ("blink", "Piscar"), ("glow", "Brilhar"), ("heartbeat", "Batimento")]
    static func pick(_ ids: String) -> Table { ids.split(separator: " ").compactMap { id in anims.first { $0.0 == id } } }
    static let animsIn = pick("none fade pop slideUp slideLeft slideRight zoom bounce spin drop typewriter drawon blur")
    static let animsOut = pick("none fade pop slideDown slideLeft slideRight zoom spin")
    static let animsLoop = pick("none pulse float shake wiggle spin blink glow heartbeat")
    /// Entrada e saída de um clipe isolado (editor rápido do computador).
    static let clipEffects: Table = [("none", "Nenhuma"), ("cross", "Dissolver"), ("black", "Preto"), ("slide", "Deslizar"), ("zoom", "Zoom"), ("flash", "Flash")]
    static let shapes: Table = [("rect", "Retângulo"), ("roundrect", "Retângulo arredondado"), ("ellipse", "Elipse"), ("arrow", "Seta"), ("line", "Linha"), ("highlight", "Marca-texto"), ("spotlight", "Holofote"), ("blur", "Desfocar área"), ("pixelate", "Pixelizar área"), ("star", "Estrela"), ("heart", "Coração"), ("burst", "Explosão"), ("speech", "Balão de fala"), ("check", "Visto"), ("cross", "X")]
    static let frames: Table = [("live", "Ao vivo"), ("rec", "Gravando"), ("breaking", "Urgente / plantão"), ("cctv", "Câmera de segurança"), ("call", "Chamada de vídeo"), ("story", "Story"), ("binoculars", "Binóculo"), ("viewfinder", "Visor de câmera"), ("film", "Película"), ("polaroid", "Instantânea"), ("border", "Borda"), ("tv", "TV antiga"), ("vhs", "Fita VHS"), ("comic", "Quadrinhos"), ("cinema", "Faixas de cinema"), ("phone", "Celular"), ("neonframe", "Neon")]
    static let cursors: Table = [("arrow", "Seta clara"), ("arrowDark", "Seta escura"), ("hand", "Mãozinha"), ("touch", "Toque")]
    static let clicks: Table = [("none", "Sem clique"), ("ripple", "Ondas"), ("ring", "Círculo"), ("double", "Clique duplo"), ("right", "Clique direito"), ("tap", "Toque")]
    static let sfx: Table = [("whoosh", "Whoosh"), ("riser", "Subida (tensão)"), ("pop", "Pop"), ("click", "Clique"), ("ding", "Ding"), ("chime", "Sininho"), ("boing", "Boing"), ("impact", "Impacto"), ("shutter", "Obturador de câmera"), ("typing", "Digitação"), ("notify", "Notificação"), ("glitch", "Falha digital"), ("heartbeat", "Batimento cardíaco"), ("applause", "Aplausos"), ("drumroll", "Rufar de tambores"), ("tada", "Tcham!"), ("laser", "Laser"), ("coin", "Moeda"), ("fail", "Fracasso (wah-wah)"), ("wind", "Vento"), ("swipe", "Deslizar"), ("bubble", "Bolhas"), ("alarm", "Alarme"), ("thunder", "Trovão")]
    static let beds: Table = [("news", "Telejornal"), ("sports", "Esportes"), ("education", "Educação"), ("pop", "Pop animado"), ("documentary", "Documentário"), ("epic", "Épico"), ("horror", "Terror"), ("cartoon", "Desenho animado"), ("travel", "Viagem"), ("romantic", "Romântico"), ("gaming", "Games (8 bits)"), ("podcast", "Podcast"), ("corporate", "Corporativo"), ("lofi", "Lo-fi"), ("ambient", "Ambiente"), ("suspense", "Suspense")]
}
