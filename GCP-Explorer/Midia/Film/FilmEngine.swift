import AVFoundation
import ImageIO
import UIKit
import UniformTypeIdentifiers
import VideoToolbox

/// Filme montado: linha do tempo, imagem e som prontos para o player ou para exportar.
struct BuiltFilm {
    let timeline: AVComposition
    let video: AVVideoComposition
    let audio: AVAudioMix
    let box: FilmSceneBox
    let project: FilmProject
    let missing: [String]
    /// Vídeos com faixa de som (por mídia).
    let audible: Set<UUID>
    fileprivate let lanes: FilmLanes
    fileprivate let sources: [String: URL]
}

private struct FilmLanes {
    var clips: [CMPersistentTrackID?] = [nil, nil]
    var audio: [UUID: CMPersistentTrackID] = [:]
}

struct FilmExportOptions: Equatable {
    enum Container: String, CaseIterable, Identifiable { case mp4, mov, gif; var id: Self { self } }
    enum Codec: String, CaseIterable, Identifiable { case h264, hevc, prores; var id: Self { self } }
    enum Quality: String, CaseIterable, Identifiable { case high, medium, low; var id: Self { self } }
    var container = Container.mp4
    var codec = Codec.h264
    var base = 1080
    var fps = 30
    var quality = Quality.high
    var withAudio = true

    func size(_ f: FrameFormat) -> CGSize {
        if container == .gif {
            let s = f.output(480), k = min(1, 640 / max(s.width, s.height))
            return CGSize(width: (s.width * k / 2).rounded() * 2, height: (s.height * k / 2).rounded() * 2)
        }
        return f.output(CGFloat(base))
    }
    /// H.264 vai só até 4096 pixels; acima disso usa HEVC.
    func effectiveCodec(_ size: CGSize) -> Codec { codec == .h264 && max(size.width, size.height) > 4096 ? .hevc : codec }
    func bitrate(_ size: CGSize) -> Double {
        let k: Double = quality == .high ? 0.2 : quality == .medium ? 0.12 : 0.07
        let px = Double(size.width * size.height) * Double(fps)
        switch effectiveCodec(size) {
        case .prores: return px * 2.4
        case .hevc: return px * k * 0.62
        case .h264: return min(px * k, 135_000_000)
        }
    }
    func estimatedBytes(_ project: FilmProject) -> Int64 {
        let s = size(project.format)
        if container == .gif { return Int64(Double(s.width * s.height) * 0.45 * project.total * 12) }
        return Int64((bitrate(s) + 192_000) / 8 * project.total)
    }
    static func available(_ c: Codec) -> Bool {
        guard c != .h264 else { return true }
        var list: CFArray?
        VTCopyVideoEncoderList(nil, &list)
        let want = c == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_AppleProRes422
        return (list as? [[CFString: Any]])?.contains { ($0[kVTVideoEncoderList_CodecType] as? NSNumber)?.uint32Value == want } ?? false
    }
}

enum FilmEngine {
    static let scale: CMTimeScale = 60000
    static func time(_ s: Double) -> CMTime { CMTime(value: CMTimeValue((s * Double(scale)).rounded()), timescale: scale) }

    // MARK: Fontes

    private struct Source {
        let asset: AVURLAsset
        let video, audio: AVAssetTrack?
        let videoRange, audioRange: CMTimeRange
        let transform: CGAffineTransform
    }
    private actor Sources {
        static let shared = Sources()
        private var known: [URL: Source] = [:]
        func get(_ url: URL) async throws -> Source {
            if let s = known[url] { return s }
            let playable = try await MediaCompat.playableURL(for: url)
            let asset = AVURLAsset(url: playable, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            let v = try await asset.loadTracks(withMediaType: .video).first, a = try await asset.loadTracks(withMediaType: .audio).first
            let s = Source(asset: asset, video: v, audio: a, videoRange: try await v?.load(.timeRange) ?? .zero, audioRange: try await a?.load(.timeRange) ?? .zero,
                           transform: try await v?.load(.preferredTransform) ?? .identity)
            known[url] = s
            return s
        }
    }

    /// Vídeo preto curto, esticado por baixo de fotos e títulos para dar duração à linha do tempo.
    private static func filler() async throws -> AVURLAsset {
        let url = URL.cachesDirectory.appendingPathComponent("film-filler-1.mov")
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: .cachesDirectory, withIntermediateDirectories: true)
            let part = URL.cachesDirectory.appendingPathComponent("film-filler-\(UUID().uuidString).mov")
            defer { try? FileManager.default.removeItem(at: part) }
            let w = try AVAssetWriter(outputURL: part, fileType: .mov)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
            let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64])
            w.add(input)
            guard w.startWriting() else { throw w.error ?? MediaFailure.noExport }
            w.startSession(atSourceTime: .zero)
            for i in 0..<30 {
                while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
                var b: CVPixelBuffer?
                if let pool = ad.pixelBufferPool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &b) }
                guard let b else { throw MediaFailure.noExport }
                CVPixelBufferLockBaseAddress(b, []); memset(CVPixelBufferGetBaseAddress(b), 0, CVPixelBufferGetDataSize(b)); CVPixelBufferUnlockBaseAddress(b, [])
                ad.append(b, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30))
            }
            input.markAsFinished()
            await w.finishWriting()
            guard w.status == .completed else { throw w.error ?? MediaFailure.noExport }
            if !FileManager.default.fileExists(atPath: url.path) { try FileManager.default.moveItem(at: part, to: url) }
        }
        return AVURLAsset(url: url)
    }

    // MARK: Montagem

    /// Muda quando a linha do tempo precisa ser remontada; o resto (cor, títulos, volumes…) só atualiza a cena.
    static func structure(_ p: FilmProject) -> String {
        var s = p.format.rawValue
        for x in p.layout() { s += "|\(x.clip.kind.rawValue)\(x.clip.mediaID)\(x.clip.start),\(x.clip.end),\(x.clip.speed),\(x.start),\(x.transOut)" }
        for a in p.audio { s += "#\(a.mediaID?.uuidString ?? a.sound ?? "")\(a.id),\(a.start),\(a.offset),\(a.length)" }
        return s
    }

    @MainActor
    static func scene(_ p: FilmProject, library: MediaLibrary, transforms: [UUID: CGAffineTransform] = [:]) -> FilmScene {
        var s = FilmScene(p)
        for c in p.clips where c.kind == .photo { if let u = library.file(for: c.mediaID) { s.photos[c.mediaID] = u } }
        s.transforms = transforms
        return s
    }

    @MainActor
    static func make(_ project: FilmProject, library: MediaLibrary, size: CGSize? = nil, fps: Int = 30, waitAnalysis: Bool = false) async throws -> BuiltFilm {
        guard !project.clips.isEmpty else { throw FilmFailure.message(L("Adicione fotos ou vídeos antes de exportar.")) }
        var files: [UUID: URL] = [:], missing: [String] = []
        for c in project.clips where c.kind != .title {
            if let u = library.file(for: c.mediaID), FileManager.default.fileExists(atPath: u.path) { files[c.mediaID] = u } else if !missing.contains(c.name) { missing.append(c.name) }
        }
        for a in project.audio {
            guard let id = a.mediaID else { continue }
            if let u = library.file(for: id), FileManager.default.fileExists(atPath: u.path) { files[id] = u } else if !missing.contains(a.name) { missing.append(a.name) }
        }
        let base = scene(project, library: library)
        return try await assemble(project, files: files, missing: missing, scene: base, size: size ?? project.format.size, fps: fps, waitAnalysis: waitAnalysis)
    }

    private static func assemble(_ project: FilmProject, files: [UUID: URL], missing: [String], scene: FilmScene, size: CGSize, fps: Int, waitAnalysis: Bool) async throws -> BuiltFilm {
        var missing = missing, scene = scene
        let slots = scene.slots, total = time(scene.total), comp = AVMutableComposition()
        guard let fillTrack = comp.addMutableTrack(withMediaType: .video, preferredTrackID: 1),
              let a = comp.addMutableTrack(withMediaType: .video, preferredTrackID: 2), let b = comp.addMutableTrack(withMediaType: .video, preferredTrackID: 3) else { throw MediaFailure.noExport }
        let fill = try await filler()
        guard let ft = try await fill.loadTracks(withMediaType: .video).first else { throw MediaFailure.noVideo }
        try fillTrack.insertTimeRange(CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1)), of: ft, at: .zero)
        fillTrack.scaleTimeRange(CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1)), toDuration: total)
        let video = [a, b]
        var dialog: [AVMutableCompositionTrack?] = [nil, nil], lanes = FilmLanes(), used: [Set<Int>] = [[], []], audible: Set<UUID> = [], sources: [String: URL] = [:]
        for s in slots where s.clip.kind == .video {
            try Task.checkCancellation()
            guard let url = files[s.clip.mediaID] else { continue }
            let src: Source
            do { src = try await Sources.shared.get(url) } catch is CancellationError { throw CancellationError() }
            catch { missing.append(s.clip.name + " (" + error.localizedDescription + ")"); continue }
            scene.transforms[s.clip.mediaID] = src.transform
            sources[s.clip.mediaID.uuidString] = src.asset.url
            let p = s.index % 2, at = time(s.start), until = time(s.end)
            let want = CMTimeRange(start: time(s.clip.start), end: time(max(s.clip.end, s.clip.start + 0.02)))
            if let v = src.video { try place(v, src.videoRange, want, on: video[p], at: at, until: until, speed: s.clip.speed, freeze: true); used[p].insert(s.index) }
            if let au = src.audio {
                audible.insert(s.clip.mediaID)
                if dialog[p] == nil { dialog[p] = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: CMPersistentTrackID(10 + p)); lanes.clips[p] = dialog[p]?.trackID }
                if let t = dialog[p] { try place(au, src.audioRange, want, on: t, at: at, until: until, speed: s.clip.speed, freeze: false) }
            }
        }
        // trilhas do projeto: cada uma numa faixa livre
        var rows: [(track: AVMutableCompositionTrack, end: Double)] = []
        for au in project.audio.sorted(by: { $0.start < $1.start }) where au.start < scene.total {
            try Task.checkCancellation()
            var file = au.mediaID.flatMap { files[$0] }
            if file == nil, let id = au.sound { file = try await FilmSoundBank.url(for: id) }
            guard let file else { continue }
            let src: Source
            do { src = try await Sources.shared.get(file) } catch is CancellationError { throw CancellationError() }
            catch { missing.append(au.name + " (" + error.localizedDescription + ")"); continue }
            guard let track = src.audio else { continue }
            sources[au.id.uuidString] = src.asset.url
            let end = min(au.end, scene.total)
            var i = rows.firstIndex { $0.end <= au.start + 1e-6 }
            if i == nil, let t = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: CMPersistentTrackID(20 + rows.count)) { rows.append((t, 0)); i = rows.count - 1 }
            guard let i else { continue }
            try place(track, src.audioRange, CMTimeRange(start: time(au.offset), duration: time(end - au.start)), on: rows[i].track, at: time(au.start), until: time(end), speed: 1, freeze: false)
            rows[i].end = end
            lanes.audio[au.id] = rows[i].track.trackID
        }

        let box = FilmSceneBox(scene)
        let film = AVMutableVideoComposition()
        film.customVideoCompositorClass = FilmCompositor.self
        film.renderSize = size
        film.frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
        film.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        film.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        film.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        let cuts = Set(slots.flatMap { [time($0.start).value, time($0.end).value] } + [0, total.value]).filter { $0 >= 0 && $0 <= total.value }.sorted()
        var list: [FilmInstruction] = []
        for (x, y) in zip(cuts, cuts.dropFirst()) {
            let mid = Double(x + y) / 2 / Double(scale)
            let active = slots.filter { mid >= $0.start && mid < $0.end && used[$0.index % 2].contains($0.index) }.map { video[$0.index % 2].trackID }
            list.append(FilmInstruction(CMTimeRange(start: CMTime(value: x, timescale: scale), end: CMTime(value: y, timescale: scale)), required: active, tracks: [a.trackID, b.trackID], box: box))
        }
        film.instructions = list
        for t in [a, b] where t.segments.isEmpty { comp.removeTrack(t) }
        let mix = try await self.mix(project, lanes: lanes, audible: audible, sources: sources, wait: waitAnalysis)
        return BuiltFilm(timeline: comp, video: film, audio: mix, box: box, project: project, missing: missing, audible: audible, lanes: lanes, sources: sources)
    }

    /// Insere um trecho da fonte, com velocidade; se a fonte acabar antes, congela a borda.
    private static func place(_ track: AVAssetTrack, _ available: CMTimeRange, _ want: CMTimeRange, on out: AVMutableCompositionTrack, at: CMTime, until: CMTime, speed: Double, freeze: Bool) throws {
        let have = CMTimeRangeGetIntersection(want, otherRange: available), slot = CMTimeSubtract(until, at)
        guard slot > .zero else { return }
        let frame = CMTime(value: 1, timescale: 30)
        func scaled(_ r: CMTimeRange, _ at: CMTime, _ d: CMTime) throws {
            guard r.duration > .zero, d > .zero else { return }
            if at > out.timeRange.end, out.segments.isEmpty || CMTimeSubtract(at, out.timeRange.end) > .zero { out.insertEmptyTimeRange(CMTimeRange(start: out.timeRange.end.isValid ? out.timeRange.end : .zero, end: at)) }
            try out.insertTimeRange(r, of: track, at: at)
            if r.duration != d { out.scaleTimeRange(CMTimeRange(start: at, duration: r.duration), toDuration: d) }
        }
        guard have.duration > .zero else {
            guard freeze, available.duration > .zero else { return }
            let d = min(frame, available.duration)
            try scaled(CMTimeRange(start: want.start >= available.end ? CMTimeSubtract(available.end, d) : available.start, duration: d), at, slot)
            return
        }
        let lead = time(CMTimeSubtract(have.start, want.start).seconds / speed)
        let main = min(time(have.duration.seconds / speed), CMTimeSubtract(slot, lead)), tail = CMTimeSubtract(CMTimeSubtract(slot, lead), main)
        if freeze, lead > .zero { try scaled(CMTimeRange(start: have.start, duration: min(frame, have.duration)), at, lead) }
        // diferenças de arredondamento entram no próprio trecho
        let small = tail.seconds < 0.04
        try scaled(have, CMTimeAdd(at, lead), small ? CMTimeAdd(main, tail) : main)
        if freeze, !small { let d = min(frame, have.duration); try scaled(CMTimeRange(start: CMTimeSubtract(have.end, d), duration: d), CMTimeAdd(CMTimeAdd(at, lead), main), tail) }
    }

    // MARK: Som

    /// Volumes com fades, redução sob a fala e corte de pausas.
    private static func mix(_ p: FilmProject, lanes: FilmLanes, audible: Set<UUID>, sources: [String: URL], wait: Bool) async throws -> AVAudioMix {
        let slots = p.layout()
        var known: [URL: FilmAudioAnalysis] = [:]
        let ducks = p.duck && p.audio.contains { $0.kind == .music }
        var need: Set<URL> = []
        for s in slots where s.clip.kind == .video && !s.clip.muted && audible.contains(s.clip.mediaID) && (ducks || s.clip.gate) { if let u = sources[s.clip.mediaID.uuidString] { need.insert(u) } }
        for a in p.audio where a.gate || (ducks && a.kind == .voice) { if let u = sources[a.id.uuidString] { need.insert(u) } }
        for u in need {
            if wait { do { known[u] = try await FilmAnalyzer.shared.audio(u) } catch is CancellationError { throw CancellationError() } catch {} }
            else { known[u] = await FilmAnalyzer.shared.ready(u) }
        }
        func analysis(_ key: String) -> FilmAudioAnalysis? { sources[key].flatMap { known[$0] } }
        func context(_ t: Double) -> FilmProject.AudioContext {
            var c = FilmProject.AudioContext(), speech: Double?
            for a in p.audio where a.kind == .voice && t >= a.start && t < a.end && a.volume > 0 {
                c.voice = true
                if let an = analysis(a.id.uuidString) { speech = max(speech ?? 0, an.speech(at: a.offset + t - a.start)) }
            }
            for s in slots where s.clip.kind == .video && !s.clip.muted && s.clip.volume > 0 && t >= s.start && t < s.end && audible.contains(s.clip.mediaID) {
                c.clipAudio = true
                if let an = analysis(s.clip.mediaID.uuidString) { speech = max(speech ?? 0, an.speech(at: s.clip.sourceTime(t - s.start))) }
            }
            c.speech = speech
            return c
        }
        var byTrack: [CMPersistentTrackID: AVMutableAudioMixInputParameters] = [:]
        func params(_ id: CMPersistentTrackID) -> AVMutableAudioMixInputParameters {
            if let q = byTrack[id] { return q }
            let q = AVMutableAudioMixInputParameters()
            q.trackID = id; q.audioTimePitchAlgorithm = .spectral
            q.setVolume(0, at: .zero)
            byTrack[id] = q
            return q
        }
        func write(_ id: CMPersistentTrackID, _ from: Double, _ to: Double, _ corners: [Double], fine: Bool, _ gain: (Double) -> Double) {
            guard to - from > 0.002 else { return }
            let q = params(id)
            // sem envelope, só as quinas importam
            var ts = corners.filter { $0 > from && $0 < to }
            if fine { ts += stride(from: from, to: to, by: 0.05) } else { ts += stride(from: from, to: to, by: 0.5) }
            ts = Array(Set(([from, to] + ts).map { ($0 * 1000).rounded() / 1000 })).sorted()
            let e = 1e-4
            var pts = ts.map { (t: $0, g: gain(min(to - e, max(from + e, $0)))) }
            pts = simplify(pts)
            for (x, y) in zip(pts, pts.dropFirst()) {
                q.setVolumeRamp(fromStartVolume: Float(x.g), toEndVolume: Float(y.g), timeRange: CMTimeRange(start: time(x.t), end: time(y.t)))
            }
            q.setVolume(0, at: time(to))
        }
        for s in slots where s.clip.kind == .video {
            guard let id = lanes.clips[s.index % 2], audible.contains(s.clip.mediaID) else { continue }
            let an = s.clip.gate ? analysis(s.clip.mediaID.uuidString) : nil
            write(id, s.start, s.end, [s.start + s.transIn, s.end - s.transOut, s.start + s.clip.fadeIn, s.end - s.clip.fadeOut], fine: an != nil) { t in
                p.gain(of: s, at: t, activity: an?.activity(at: s.clip.sourceTime(t - s.start)))
            }
        }
        let edges = slots.flatMap { [$0.start - 0.001, $0.start, $0.end - 0.001, $0.end] } + p.audio.filter { $0.kind == .voice }.flatMap { [$0.start - 0.001, $0.start, $0.end - 0.001, $0.end] }
        for a in p.audio.sorted(by: { $0.start < $1.start }) {
            guard let id = lanes.audio[a.id] else { continue }
            let an = a.gate ? analysis(a.id.uuidString) : nil
            write(id, a.start, min(a.end, p.total), [a.start + a.fadeIn, a.end - a.fadeOut] + (a.kind == .music && p.duck ? edges : []), fine: an != nil || (a.kind == .music && p.duck)) { t in
                var c = a.kind == .music ? context(t) : FilmProject.AudioContext()
                c.activity = an?.activity(at: a.offset + t - a.start)
                return p.gain(of: a, at: t, c)
            }
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = Array(byTrack.values)
        return mix
    }
    /// Remove pontos que uma reta já representa (erro ≤ 0,015).
    private static func simplify(_ p: [(t: Double, g: Double)]) -> [(t: Double, g: Double)] {
        guard p.count > 2 else { return p }
        var keep = [Bool](repeating: false, count: p.count), stack = [(0, p.count - 1)]
        keep[0] = true; keep[p.count - 1] = true
        while let (a, b) = stack.popLast() {
            guard b - a > 1 else { continue }
            var worst = 0.015, at = -1
            for i in (a + 1)..<b {
                let q = (p[i].t - p[a].t) / max(1e-6, p[b].t - p[a].t), d = abs(p[i].g - (p[a].g + (p[b].g - p[a].g) * q))
                if d > worst { worst = d; at = i }
            }
            if at > 0 { keep[at] = true; stack.append((a, at)); stack.append((at, b)) }
        }
        return zip(p, keep).filter(\.1).map(\.0)
    }
    /// Refaz só os volumes de um filme já montado.
    static func remix(_ film: BuiltFilm, project: FilmProject, wait: Bool) async throws -> AVAudioMix {
        try await mix(project, lanes: film.lanes, audible: film.audible, sources: film.sources, wait: wait)
    }

    // MARK: Exportar

    static func export(_ film: BuiltFilm, filename: String) async throws -> URL {
        try await export(film, options: FilmExportOptions(), filename: filename) { _ in }
    }

    @MainActor
    static func export(_ project: FilmProject, library: MediaLibrary, options: FilmExportOptions, filename: String, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let film = try await make(project, library: library, size: options.size(project.format), fps: options.container == .gif ? 12 : options.fps, waitAnalysis: true)
        guard film.missing.isEmpty else { throw FilmFailure.message(L("Mídias ausentes: {0}. Troque ou remova esses clipes antes de exportar.", film.missing.joined(separator: ", "))) }
        return try await export(film, options: options, filename: filename, progress: progress)
    }

    static func export(_ film: BuiltFilm, options: FilmExportOptions, filename: String, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let safe = filename.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>\n")).joined(separator: "-")
        let folder = URL.temporaryDirectory.appendingPathComponent("FilmExport", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(safe.isEmpty ? "Filme" : safe).appendingPathExtension(options.container.rawValue)
        try? FileManager.default.removeItem(at: url)
        try room(for: options.estimatedBytes(film.project), at: folder)
        do {
            if options.container == .gif { try await gif(film, to: url, progress: progress) }
            else {
                // o leitor do sistema às vezes trava sem erro: recomeça sozinho
                var tries = 0
                while true {
                    do { try await encode(film, options, to: url, progress: progress); break }
                    catch is Stalled {
                        tries += 1
                        stalls += 1
                        try? FileManager.default.removeItem(at: url)
                        if tries == 3 { throw FilmFailure.message(L("A exportação travou. Feche outros apps ou escolha uma resolução menor e tente de novo.")) }
                    }
                }
            }
            return url
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw explain(error)
        }
    }
    static func room(for bytes: Int64, at url: URL) throws {
        let free = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? 0
        guard free == 0 || free > bytes + 50_000_000 else {
            throw FilmFailure.message(L("Espaço insuficiente: o filme precisa de cerca de {0} e há {1} livres.", ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file), ByteCountFormatter.string(fromByteCount: free, countStyle: .file)))
        }
    }
    private static func explain(_ error: Error) -> Error {
        var e: NSError? = error as NSError
        while let x = e {
            if x.domain == AVFoundationErrorDomain, x.code == AVError.diskFull.rawValue { return FilmFailure.message(L("O armazenamento encheu durante a exportação. Libere espaço e tente de novo.")) }
            if x.domain == NSPOSIXErrorDomain, x.code == Int(ENOSPC) { return FilmFailure.message(L("O armazenamento encheu durante a exportação. Libere espaço e tente de novo.")) }
            e = x.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return error
    }

    private struct Stalled: Error {}
    /// Quantas vezes a exportação precisou recomeçar (diagnóstico e testes).
    nonisolated(unsafe) static var stalls = 0
    /// Segundos sem nenhum quadro até considerar que travou.
    nonisolated(unsafe) static var patience = 20.0

    private final class Job: @unchecked Sendable {
        let readers: [AVAssetReader], writer: AVAssetWriter
        private var touched = DispatchTime.now(), stuck = false
        private let lock = NSLock()
        private var stopped = false
        init(_ r: [AVAssetReader], _ w: AVAssetWriter) { readers = r; writer = w }
        var stalled: Bool { lock.lock(); defer { lock.unlock() }; return stuck }
        private func touch() { lock.lock(); touched = .now(); lock.unlock() }
        /// Sem quadros por muito tempo: solta o leitor preso.
        func watch() async {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                lock.lock(); let idle = Double(DispatchTime.now().uptimeNanoseconds - touched.uptimeNanoseconds) / 1e9; lock.unlock()
                guard !Task.isCancelled, idle > FilmEngine.patience else { continue }
                lock.lock(); stuck = true; lock.unlock()
                cancel(); return
            }
        }
        var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
        func cancel() { lock.lock(); stopped = true; lock.unlock(); readers.forEach { $0.cancelReading() } }
        /// Copia uma saída inteira para o arquivo.
        func pump(_ out: AVAssetReaderOutput, _ input: AVAssetWriterInput, _ label: String, each: @escaping (CMTime) -> Void) async {
            let q = DispatchQueue(label: label, qos: .userInitiated)
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                var finished = false
                input.requestMediaDataWhenReady(on: q) { [self] in
                    guard !finished else { return }
                    while input.isReadyForMoreMediaData {
                        let ok: Bool = autoreleasepool {
                            guard !cancelled, writer.status == .writing, let s = out.copyNextSampleBuffer() else { return false }
                            touch(); each(CMSampleBufferGetPresentationTimeStamp(s))
                            return input.append(s)
                        }
                        if !ok { finished = true; input.markAsFinished(); done.resume(); return }
                    }
                }
            }
        }
    }

    private static func encode(_ film: BuiltFilm, _ o: FilmExportOptions, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let size = film.video.renderSize, codec = o.effectiveCodec(size)
        guard FilmExportOptions.available(codec) else { throw FilmFailure.message(L("Este aparelho não codifica neste formato. Escolha H.264.")) }
        let reader = try AVAssetReader(asset: film.timeline)
        let writer = try AVAssetWriter(outputURL: url, fileType: o.container == .mov || codec == .prores ? .mov : .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let vout = AVAssetReaderVideoCompositionOutput(videoTracks: film.timeline.tracks(withMediaType: .video), videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        vout.videoComposition = film.video
        vout.alwaysCopiesSampleData = false
        guard reader.canAdd(vout) else { throw MediaFailure.noExport }
        reader.add(vout)
        var settings: [String: Any] = [AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
                                       AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]]
        switch codec {
        case .prores: settings[AVVideoCodecKey] = AVVideoCodecType.proRes422
        case .hevc:
            settings[AVVideoCodecKey] = AVVideoCodecType.hevc
            settings[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: Int(o.bitrate(size)), AVVideoExpectedSourceFrameRateKey: o.fps, AVVideoMaxKeyFrameIntervalDurationKey: 2]
        case .h264:
            settings[AVVideoCodecKey] = AVVideoCodecType.h264
            settings[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: Int(o.bitrate(size)), AVVideoExpectedSourceFrameRateKey: o.fps, AVVideoMaxKeyFrameIntervalDurationKey: 2, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel]
        }
        let vin = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        vin.expectsMediaDataInRealTime = false
        guard writer.canAdd(vin) else { throw FilmFailure.message(L("Este aparelho não codifica neste formato. Escolha H.264.")) }
        writer.add(vin)
        var sound: (AVAssetReaderAudioMixOutput, AVAssetWriterInput)?, readers = [reader]
        let tracks = film.timeline.tracks(withMediaType: .audio)
        if o.withAudio, !tracks.isEmpty {
            let pcm: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false]
            let aout = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: pcm)
            aout.audioMix = film.audio; aout.audioTimePitchAlgorithm = .spectral; aout.alwaysCopiesSampleData = false
            let ain = AVAssetWriterInput(mediaType: .audio, outputSettings: codec == .prores
                ? [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
                : [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000])
            ain.expectsMediaDataInRealTime = false
            // leitor próprio para o som: vídeo e áudio não esperam um pelo outro
            let ears = try AVAssetReader(asset: film.timeline)
            guard ears.canAdd(aout), writer.canAdd(ain) else { throw MediaFailure.noExport }
            ears.add(aout); writer.add(ain); readers.append(ears)
            sound = (aout, ain)
        }
        for r in readers { guard r.startReading() else { throw r.error ?? MediaFailure.noExport } }
        guard writer.startWriting() else { throw writer.error ?? MediaFailure.noExport }
        writer.startSession(atSourceTime: .zero)
        let job = Job(readers, writer), total = max(0.01, film.timeline.duration.seconds)
        let guardian = Task { await job.watch() }
        await withTaskCancellationHandler {
            async let v: Void = job.pump(vout, vin, "film.export.video") { progress(min(0.99, $0.seconds / total)) }
            if let sound { await job.pump(sound.0, sound.1, "film.export.audio") { _ in } }
            await v
        } onCancel: { job.cancel() }
        guardian.cancel()
        if job.stalled, !Task.isCancelled { writer.cancelWriting(); throw Stalled() }
        if job.cancelled || Task.isCancelled { readers.forEach { $0.cancelReading() }; writer.cancelWriting(); throw CancellationError() }
        if let bad = readers.first(where: { $0.status == .failed }) { writer.cancelWriting(); throw bad.error ?? MediaFailure.noExport }
        guard writer.status == .writing else { throw writer.error ?? MediaFailure.noExport }
        writer.endSession(atSourceTime: film.timeline.duration)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? MediaFailure.noExport }
        progress(1)
    }

    private static func generator(_ film: BuiltFilm) -> AVAssetImageGenerator {
        let g = AVAssetImageGenerator(asset: film.timeline)
        g.videoComposition = film.video
        g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
        return g
    }
    private static func gif(_ film: BuiltFilm, to url: URL, progress: @Sendable (Double) -> Void) async throws {
        let total = film.timeline.duration.seconds
        guard total <= 60 else { throw FilmFailure.message(L("GIF vai até 60 segundos. Exporte em MP4 ou encurte o filme.")) }
        let n = max(1, Int(total * 12)), g = generator(film)
        guard let out = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, n, nil) else { throw MediaFailure.noExport }
        CGImageDestinationSetProperties(out, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for i in 0..<n {
            try Task.checkCancellation()
            let img = try await g.image(at: time(Double(i) / 12)).image
            // centésimos de segundo: alterna 8 e 9 para dar 12 quadros por segundo
            let delay = Double(Int(Double(i + 1) * 100 / 12) - Int(Double(i) * 100 / 12)) / 100
            CGImageDestinationAddImage(out, img, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay, kCGImagePropertyGIFUnclampedDelayTime: delay]] as CFDictionary)
            progress(Double(i + 1) / Double(n) * 0.95)
        }
        guard CGImageDestinationFinalize(out) else { throw MediaFailure.noExport }
        progress(1)
    }
    static func snapshot(_ film: BuiltFilm, at t: Double) async throws -> CGImage {
        try await generator(film).image(at: time(min(max(0, t), max(0, film.timeline.duration.seconds - 0.02)))).image
    }
}
