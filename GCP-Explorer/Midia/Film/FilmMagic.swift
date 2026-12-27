import AVFoundation
import Foundation

struct FilmMagicOptions: Equatable {
    enum Music: Hashable { case auto, none, item(UUID) }
    enum Pace: String, CaseIterable { case fast, medium, slow }
    var title = "", subtitle = "", ending = ""
    var theme = "cinema"
    var pace = Pace.medium
    var format = FrameFormat.landscape
    var music = Music.auto
    /// Duração desejada em segundos (0 = automática).
    var length = 0.0
    var best = true, beat = true, silence = false, follow = true
}

extension FilmProject {
    /// Duração e presença de imagem/som de um item da biblioteca.
    static func probe(_ url: URL) async throws -> (duration: Double, size: CGSize) {
        let asset = AVURLAsset(url: try await MediaCompat.playableURL(for: url), options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let d = try await asset.load(.duration).seconds
        var size = CGSize.zero
        if let v = try await asset.loadTracks(withMediaType: .video).first {
            let r = CGRect(origin: .zero, size: try await v.load(.naturalSize)).applying(try await v.load(.preferredTransform))
            size = CGSize(width: abs(r.width), height: abs(r.height))
        }
        return (d.isFinite ? d : 0, size)
    }

    /// Clipes e trilhas prontos para entrar no filme.
    @MainActor
    static func pieces(items: [MediaItem], library: MediaLibrary) async throws -> (clips: [FilmClip], audio: [FilmAudio], failures: [String]) {
        var clips: [FilmClip] = [], audio: [FilmAudio] = [], failures: [String] = []
        for item in items {
            try Task.checkCancellation()
            switch item.kind {
            case .photo: clips.append(.photo(item))
            case .video, .audio:
                do {
                    let p = try await probe(library.file(for: item))
                    guard p.duration > 0.05 else { throw MediaFailure.invalidRange }
                    if item.kind == .video, p.size.width > 0 { clips.append(FilmClip(mediaID: item.id, name: item.originalName, duration: p.duration, end: p.duration)) }
                    else { audio.append(FilmAudio(kind: .music, mediaID: item.id, name: item.originalName, duration: p.duration)) }
                } catch is CancellationError { throw CancellationError() }
                catch { failures.append("\(item.originalName): \(error.localizedDescription)") }
            }
        }
        return (clips, audio, failures)
    }

    /// Acrescenta mídias ao filme aberto (vídeos e fotos no fim; áudio como trilha) e grava.
    @MainActor
    static func append(items: [MediaItem], library: MediaLibrary) async throws {
        let p = try await pieces(items: items, library: library)
        guard !p.clips.isEmpty || !p.audio.isEmpty else { throw FilmFailure.message(p.failures.first ?? L("Selecione fotos ou vídeos na galeria para criar o filme.")) }
        var film = library.film
        film.append(p.clips, p.audio)
        film.normalize { library.item($0) }
        film.modified = Date()
        library.save(film)
        if !p.failures.isEmpty { library.error = p.failures.joined(separator: "\n") }
    }
    mutating func append(_ new: [FilmClip], _ sounds: [FilmAudio]) {
        let th = FilmTheme.named(theme)
        for var c in new {
            if !clips.isEmpty, clips[clips.count - 1].transition.type == "none", theme != "simple" {
                let i = clips.count - 1
                clips[i].transition = FilmTransition(type: th.mix.isEmpty ? th.transition : th.mix[i % th.mix.count], dur: th.dur)
            }
            c.transition.dur = th.dur
            clips.append(c)
        }
        for var a in sounds {
            a.start = audio.filter { $0.kind == .music }.map(\.end).max() ?? 0
            if !clips.isEmpty { if a.start >= total - 0.5 { a.start = 0 }; fit(&a) }
            audio.append(a)
        }
    }

    /// Filme mágico: melhores momentos, tema, títulos, música e cortes no ritmo.
    @MainActor
    static func magic(items: [MediaItem], music: MediaItem?, library: MediaLibrary, theme: String) async throws -> FilmProject {
        var o = FilmMagicOptions()
        o.theme = FilmTheme.all.contains { $0.id == theme } ? theme : "cinema"
        o.music = music.map { .item($0.id) } ?? .auto
        o.ending = L("Fim")
        let dates = items.compactMap { library.details(for: $0).recordedAt }.sorted()
        if let a = dates.first, let b = dates.last {
            let f = Date.FormatStyle(date: .abbreviated, time: .omitted).locale(AppLanguage.locale)
            o.title = L("Meu filme")
            o.subtitle = a.formatted(f) == b.formatted(f) ? a.formatted(f) : "\(a.formatted(f)) – \(b.formatted(f))"
        } else { o.title = L("Meu filme") }
        let p = try await pieces(items: items.filter { $0.kind != .audio }, library: library)
        guard !p.clips.isEmpty else { throw FilmFailure.message(p.failures.first ?? L("Selecione fotos ou vídeos na galeria para criar o filme.")) }
        return try await magic(clips: p.clips, options: o, library: library, keepOrder: false) { _ in }
    }

    @MainActor
    static func magic(clips source: [FilmClip], options o: FilmMagicOptions, library: MediaLibrary, keepOrder: Bool, progress: @escaping @MainActor (Double) -> Void) async throws -> FilmProject {
        var media = source.filter { $0.kind != .title }
        guard !media.isEmpty else { throw FilmFailure.message(L("Selecione fotos ou vídeos na galeria para criar o filme.")) }
        if !keepOrder {
            func date(_ c: FilmClip) -> Date { library.item(c.mediaID).map { let d = library.details(for: $0); return d.recordedAt ?? d.importedAt ?? .distantPast } ?? .distantPast }
            media = media.enumerated().sorted { let a = date($0.element), b = date($1.element); return a == b ? $0.offset < $1.offset : a < b }.map(\.element)
        }
        let segment = o.pace == .fast ? 2.5 : o.pace == .slow ? 6.5 : 4.0
        var photo = o.pace == .fast ? 2.2 : o.pace == .slow ? 4.5 : 3.2
        let videos = media.filter { $0.kind == .video }, photos = media.count - videos.count
        let budget = o.length > 0 ? max(segment * Double(videos.count), o.length - Double(photos) * photo) : 0
        let all = max(1, videos.reduce(0) { $0 + max(0.5, $1.end - $1.start) })
        if o.length > 0, videos.isEmpty { photo = FilmMath.clamp(o.length / Double(max(1, photos)), 1.2, 12) }

        var p = FilmProject(), done = 0
        p.format = o.format; p.theme = o.theme; p.name = o.title
        if !o.title.isEmpty { p.clips.append(.title(o.title, sub: o.subtitle, seconds: 3.5)) }
        for c in media {
            try Task.checkCancellation()
            if c.kind == .photo { var x = c; x.id = UUID(); x.start = 0; x.end = photo; x.duration = photo; x.kenBurns = true; p.clips.append(x); continue }
            let len = max(0.5, c.end - c.start)
            let share = o.length > 0 ? budget * len / all : min(len, segment * (o.pace == .slow ? 3 : 2))
            let n = max(1, Int((share / segment).rounded()))
            var ranges: [ClosedRange<Double>]?
            if let raw = library.file(for: c.mediaID), let url = try? await MediaCompat.playableURL(for: raw) {
                if o.silence { ranges = (try? await FilmAnalyzer.shared.audio(url))?.soundRanges(c.start, c.end) }
                if o.best, len > segment * 1.3 {
                    let step = Double(done), count = Double(max(1, videos.count))
                    let best = try? await FilmVision.highlights(url, from: c.start, to: c.end, segment: segment, count: n) { k in Task { @MainActor in progress((step + k) / count * 0.8) } }
                    try Task.checkCancellation()
                    if let best {
                        if let sound = ranges, !sound.isEmpty {
                            let both = best.flatMap { h in sound.compactMap { s -> ClosedRange<Double>? in let a = max(h.lowerBound, s.lowerBound), b = min(h.upperBound, s.upperBound); return b - a > 0.6 ? a...b : nil } }
                            ranges = both.isEmpty ? best : both
                        } else { ranges = best }
                    }
                }
            }
            if ranges?.isEmpty ?? true { ranges = [c.start...min(c.end, c.start + (o.length > 0 ? max(segment, share) : min(len, segment * 2)))] }
            for r in ranges ?? [] { var x = c; x.id = UUID(); x.start = r.lowerBound; x.end = max(r.lowerBound + 0.1, r.upperBound); p.clips.append(x) }
            done += 1
            progress(Double(done) / Double(max(1, videos.count)) * 0.8)
        }
        if !o.ending.isEmpty { p.clips.append(.title(o.ending, style: "credits", seconds: 4.5)) }
        p.apply(theme: o.theme)
        p.clips[p.clips.count - 1].transition.type = "none"

        switch o.music {
        case .none: break
        case .item(let id):
            if let item = library.item(id) {
                let d = try await probe(library.file(for: item)).duration
                var a = FilmAudio(kind: .music, mediaID: id, name: item.originalName, duration: d)
                p.fit(&a); p.audio.append(a)
            }
        case .auto:
            let s = FilmTheme.named(o.theme).sound, id = "bed:\(s):\(Int(min(600, max(10, (p.total + 2).rounded(.up)))))"
            _ = try await FilmSoundBank.url(for: id)
            var a = FilmAudio(kind: .music, sound: id, name: FilmNames.label(s, in: FilmNames.beds), duration: FilmSoundBank.duration(id))
            p.fit(&a); p.audio.append(a)
        }
        progress(0.9)
        if o.beat, let a = p.audio.first { _ = try? await p.cutToBeat(a.id, library: library) }
        if o.follow {
            var turned = false
            for c in p.clips.filter({ $0.kind == .video }).prefix(6) {
                guard let u = library.file(for: c.mediaID), let s = try? await probe(u).size, s.width > 0, s.height > 0 else { continue }
                if (s.width >= s.height) != (o.format.size.width >= o.format.size.height) { turned = true }
            }
            if turned { try await p.reframe(library: library) { progress(0.9 + $0 * 0.1) } }
        }
        try Task.checkCancellation()
        p.modified = Date()
        p.normalize { library.item($0) }
        progress(1)
        return p
    }

    // MARK: Automações

    @MainActor
    func audioURL(_ a: FilmAudio, _ library: MediaLibrary) async throws -> URL {
        if let id = a.mediaID, let u = library.file(for: id) { return try await MediaCompat.playableURL(for: u) }
        if let s = a.sound { return try await FilmSoundBank.url(for: s) }
        throw FilmFailure.message(L("Arquivo não encontrado: {0}", a.name))
    }
    @MainActor
    func clipURL(_ c: FilmClip, _ library: MediaLibrary) async throws -> URL {
        guard let u = library.file(for: c.mediaID) else { throw FilmFailure.message(L("Arquivo não encontrado: {0}", c.name)) }
        return try await MediaCompat.playableURL(for: u)
    }

    /// Corta as pausas de um clipe. Devolve (partes, segundos removidos).
    @MainActor
    mutating func removeSilences(_ id: UUID, library: MediaLibrary) async throws -> (Int, Double) {
        guard let c = clips.first(where: { $0.id == id }), c.kind == .video else { return (0, 0) }
        let an = try await FilmAnalyzer.shared.audio(clipURL(c, library))
        let parts = an.soundRanges(c.start, c.end), kept = parts.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
        guard !parts.isEmpty, c.end - c.start - kept >= 0.4, let i = clips.firstIndex(where: { $0.id == id }) else { return (0, 0) }
        clips.replaceSubrange(i...i, with: parts.enumerated().map { n, r in
            var x = c
            x.id = n == 0 ? c.id : UUID(); x.start = r.lowerBound; x.end = r.upperBound
            if n < parts.count - 1 { x.transition.type = "none"; x.fadeOut = 0; x.exit = "none" }
            if n > 0 { x.fadeIn = 0; x.entry = "none" }
            return x
        })
        return (parts.count, c.end - c.start - kept)
    }

    @MainActor
    private func beats(_ a: FilmAudio, _ library: MediaLibrary) async throws -> (Int, [Double]) {
        let an = try await FilmAnalyzer.shared.audio(audioURL(a, library)), r = an.beats()
        return (r.bpm, r.times.map { a.start + $0 - a.offset }.filter { $0 >= a.start && $0 < a.end })
    }
    /// Cada troca de clipe cai numa batida. Devolve o andamento.
    @MainActor @discardableResult
    mutating func cutToBeat(_ id: UUID, library: MediaLibrary) async throws -> Int {
        guard let a = audio.first(where: { $0.id == id }) else { return 0 }
        let (bpm, all) = try await beats(a, library), times = all.filter { $0 > a.start + 0.2 }
        guard bpm > 0, !times.isEmpty else { throw FilmFailure.message(L("Não consegui encontrar o ritmo desta música.")) }
        for i in clips.indices where clips[i].transition.type != "none" { clips[i].transition.dur = min(clips[i].transition.dur, 0.4) }
        for i in clips.indices.dropLast() {
            let s = layout()[i], c = clips[i], least = c.kind == .video ? 0.8 : 1
            guard let target = times.first(where: { $0 >= s.start + least && $0 >= s.end - 0.6 * 120 / Double(bpm) }) ?? times.last(where: { $0 >= s.start + least }) else { break }
            // a transição pode encolher junto com o clipe: ajusta em duas passagens
            for _ in 0..<2 {
                let len = target - layout()[i].start + transitionLength(after: i) / 2
                if c.kind == .video { clips[i].end = min(c.duration, c.start + len * c.speed) }
                else { let d = max(0.5, len); clips[i].end = d; clips[i].duration = d }
            }
        }
        let end = total
        for i in audio.indices where audio[i].kind == .music && audio[i].end > end { audio[i].length = max(0.5, end - audio[i].start) }
        return bpm
    }
    @MainActor
    mutating func markBeats(_ id: UUID, library: MediaLibrary) async throws -> Int {
        guard let a = audio.first(where: { $0.id == id }) else { return 0 }
        let (bpm, times) = try await beats(a, library)
        guard !times.isEmpty else { throw FilmFailure.message(L("Não consegui encontrar o ritmo desta música.")) }
        markers.removeAll { $0.name == "♪" }
        for (i, t) in times.enumerated() where i % 2 == 0 { markers.append(FilmMarker(t: (t * 100).rounded() / 100, name: "♪", color: "#bf5af2")) }
        markers.sort { $0.t < $1.t }
        return bpm
    }

    /// Alinha um áudio gravado à parte ao som do vídeo. Devolve (atraso, clipe).
    @MainActor
    mutating func sync(_ id: UUID, library: MediaLibrary) async throws -> (Double, UUID) {
        let slots = layout().filter { $0.clip.kind == .video }
        guard let i = audio.firstIndex(where: { $0.id == id }), let s = slots.first(where: { audio[i].start < $0.end && audio[i].end > $0.start }) ?? slots.first else {
            throw FilmFailure.message(L("Adicione um vídeo com som para sincronizar."))
        }
        let video = try await FilmAnalyzer.shared.audio(clipURL(s.clip, library)), sound = try await FilmAnalyzer.shared.audio(audioURL(audio[i], library))
        let r = await Task.detached { sound.sync(to: video) }.value
        guard r.confidence >= 0.08, r.distinct >= 1.15 else { throw FilmFailure.message(L("Não encontrei o mesmo som no vídeo. Confira se o áudio e o vídeo são da mesma gravação.")) }
        var start = s.start + (audio[i].offset + r.lag - s.clip.start) / s.clip.speed
        if start < 0 { audio[i].offset -= start; audio[i].length = max(0.5, audio[i].length + start); start = 0 }
        audio[i].start = (start * 1000).rounded() / 1000
        return (r.lag, s.clip.id)
    }

    /// Reenquadramento inteligente: segue rostos e assunto em todos os clipes.
    @MainActor
    mutating func reframe(only: UUID? = nil, library: MediaLibrary, progress: @escaping @MainActor (Double) -> Void) async throws {
        let list = clips.filter { $0.kind != .title && (only == nil || $0.id == only) }
        var tracks: [UUID: [FilmTrackPoint]] = [:], problem: Error?
        for (n, c) in list.enumerated() {
            try Task.checkCancellation()
            do {
                if c.kind == .photo {
                    guard let u = library.file(for: c.mediaID) else { continue }
                    tracks[c.id] = await Task.detached { FilmVision.photoTrack(u) }.value
                } else {
                    let u = try await clipURL(c, library), count = Double(list.count)
                    let s = try await FilmVision.scan(u, from: c.start, to: c.end, step: max(0.25, (c.end - c.start) / 80), subjects: true) { k in Task { @MainActor in progress((Double(n) + min(1, k)) / count) } }
                    tracks[c.id] = FilmVision.path(s)
                }
            } catch is CancellationError { throw CancellationError() } catch { problem = error }
        }
        if tracks.isEmpty, let problem { throw problem }
        for i in clips.indices { if let t = tracks[clips[i].id], !t.isEmpty { clips[i].track = t; clips[i].follow = true; clips[i].fit = "cover"; clips[i].panX = 0; clips[i].panY = 0 } }
    }

    /// Separa o som do vídeo numa trilha de voz.
    mutating func detachAudio(_ id: UUID) -> UUID? {
        guard let s = layout().first(where: { $0.clip.id == id }), s.clip.kind == .video else { return nil }
        var a = FilmAudio(kind: .voice, mediaID: s.clip.mediaID, name: s.clip.name, duration: s.clip.duration, start: s.start)
        a.offset = s.clip.start; a.length = min(s.length, s.clip.duration - s.clip.start); a.volume = min(150, s.clip.volume)
        clips[s.index].muted = true
        audio.append(a)
        return a.id
    }

    mutating func apply(template id: String, title: String, at t: Double, replace: Bool) {
        let tp = FilmCatalog.template(id, title: title)
        if replace { overlays = [] }
        for var o in tp.overlays { o.id = UUID(); o.start += replace ? 0 : t; overlays.append(o) }
        if let v = tp.look { look = v }; if let v = tp.letterbox { letterbox = v }; if let v = tp.vignette { vignette = v }
        if let v = tp.grain { grain = v }; if let v = tp.format { format = v }
    }
}
