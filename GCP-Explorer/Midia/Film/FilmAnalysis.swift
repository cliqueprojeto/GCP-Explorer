import AVFoundation
import CoreGraphics
import Foundation
import Vision

/// Análises no aparelho: fala, silêncios, batidas, sincronia, movimento e assunto.
final class FilmAudioAnalysis {
    static let rate = 100.0
    private static let sampleRate = 8000.0
    let duration: Double
    let db, activity, speech, onset, wave: [Float]
    let floor: Float

    init(_ x: [Float]) {
        let sr = Self.sampleRate, hop = Int(sr / Self.rate), n = x.count / hop
        duration = Double(x.count) / sr
        var db = [Float](repeating: -100, count: n), sdb = db
        // faixa da voz (~250 Hz a ~3,4 kHz)
        var hy: Float = 0, hx: Float = 0, lp: Float = 0
        let ah = Float(exp(-2 * .pi * 250 / sr)), al = Float(1 - exp(-2 * .pi * 3400 / sr))
        x.withUnsafeBufferPointer { x in
            for f in 0..<n {
                var e: Float = 0, es: Float = 0
                for i in (f * hop)..<(f * hop + hop) {
                    let v = x[i]
                    e += v * v; hy = ah * (hy + v - hx); hx = v; lp += al * (hy - lp); es += lp * lp
                }
                db[f] = 10 * log10f(e / Float(hop) + 1e-10); sdb[f] = 10 * log10f(es / Float(hop) + 1e-10)
            }
        }
        func pct(_ s: [Float], _ q: Double) -> Float { s.isEmpty ? 0 : s[min(s.count - 1, Int(q * Double(s.count)))] }
        let so = db.sorted(), ss = sdb.sorted()
        floor = pct(so, 0.1)
        let thr = max(floor + 10, pct(so, 0.98) - 30, -72), sthr = max(pct(ss, 0.1) + 10, pct(ss, 0.98) - 30, -72)
        var act = [Float](repeating: 0, count: n), sp = act
        for f in 0..<n {
            act[f] = max(0, min(1, (db[f] - thr) / 6 + 0.5))
            sp[f] = sdb[f] > sthr && sdb[f] - db[f] > -9 ? max(0, min(1, (sdb[f] - sthr) / 6)) : 0
        }
        // Som contínuo (sem pausas): o piso fica perto do pico; ainda assim conta como som.
        if n > 0, pct(so, 0.98) > -45, pct(so, 0.98) - floor < 12 {
            for f in 0..<n where db[f] > -50 { act[f] = 1; if sdb[f] - db[f] > -9 { sp[f] = 1 } }
        }
        func smooth(_ a: [Float], _ up: Float, _ down: Float, _ hold: Int) -> [Float] {
            var o = a, v: Float = 0, h = 0
            for i in a.indices { if a[i] >= v { v += (a[i] - v) * up; h = hold } else if h > 0 { h -= 1 } else { v += (a[i] - v) * down }; o[i] = v }
            return o
        }
        var on = [Float](repeating: 0, count: n)
        for f in stride(from: 1, to: n, by: 1) { on[f] = max(0, db[f] - db[f - 1]) }
        for f in stride(from: n - 2, to: 0, by: -1) { on[f] = 0.5 * on[f] + 0.25 * (on[f - 1] + on[f + 1]) }
        self.db = db; onset = on
        activity = smooth(act, 0.5, 0.08, 30); speech = smooth(sp, 0.35, 0.06, 35)
        let cols = min(12000, max(50, x.count / 80)), step = Double(x.count) / Double(cols)
        var w = [Float](repeating: 0, count: cols), top: Float = 0
        for c in 0..<cols {
            var m: Float = 0
            for i in stride(from: Int(Double(c) * step), to: min(x.count, Int(Double(c + 1) * step)), by: 1) { m = max(m, abs(x[i])) }
            w[c] = m; top = max(top, m)
        }
        if top > 0 { for c in 0..<cols { w[c] /= top } }
        wave = w
    }

    private static func at(_ a: [Float], _ s: Double) -> Double { let i = Int((s * rate).rounded()); return a.indices.contains(i) ? Double(a[i]) : 0 }
    func speech(at s: Double) -> Double { Self.at(speech, s) }
    func activity(at s: Double) -> Double { Self.at(activity, s) }

    /// Trechos com som (fora as pausas), em segundos da fonte.
    func soundRanges(_ from: Double, _ to: Double, minSilence: Double = 0.6, pad: Double = 0.12, minKeep: Double = 0.35) -> [ClosedRange<Double>] {
        var raw: [(Int, Int)] = [], start = -1, quiet = 0
        let r = Self.rate, end = min(activity.count, Int((to * r).rounded(.up)))
        for i in stride(from: max(0, Int(from * r)), to: end, by: 1) {
            if activity[i] > 0.35 { if start < 0 { start = i }; quiet = 0 }
            else if start >= 0 { quiet += 1; if Double(quiet) >= minSilence * r { raw.append((start, i - quiet + 1)); start = -1; quiet = 0 } }
        }
        if start >= 0 { raw.append((start, end - quiet)) }
        var out: [ClosedRange<Double>] = []
        for (s, e) in raw {
            let a = max(from, Double(s) / r - pad), b = min(to, Double(e) / r + pad)
            guard b - a >= minKeep else { continue }
            if let l = out.last, a <= l.upperBound { out[out.count - 1] = l.lowerBound...max(l.upperBound, b) } else { out.append(a...b) }
        }
        return out
    }

    /// Andamento e batidas (segundos).
    func beats(min lo: Double = 60, max hi: Double = 180) -> (bpm: Int, times: [Double]) {
        let r = Self.rate, n = onset.count
        guard Double(n) >= r * 4 else { return (0, []) }
        var o2 = [Float](repeating: 0, count: n)
        for i in 0..<n { var v: Float = 0; for k in -3...3 where i + k >= 0 && i + k < n { v += onset[i + k] * (1 - Float(abs(k)) / 4) }; o2[i] = v }
        func score(_ lag: Int) -> Double { guard lag > 0, lag < n else { return 0 }; var s: Float = 0; for i in 0..<(n - lag) { s += o2[i] * o2[i + lag] }; return Double(s) / Double(n - lag) }
        var best = 0.0, lag = 0
        for l in Int((60 / hi * r).rounded())...Int((60 / lo * r).rounded()) {
            let v = score(l) * (1 - abs(log2(60 * r / Double(l) / 120)) * 0.15)
            if v > best { best = v; lag = l }
        }
        guard lag > 0 else { return (0, []) }
        let half = Int((Double(lag) / 2).rounded())
        if 60 * r / Double(half) <= hi, score(half) > 0.55 * score(lag) { lag = half }
        // refina o período (frações de quadro) para não derivar em músicas longas
        var period = Double(lag), top = -1.0, phase = 0.0
        for dp in stride(from: -0.8, through: 0.8, by: 0.02) {
            let p = Double(lag) + dp
            for ph in 0..<lag {
                var s: Float = 0, i = Double(ph)
                while Int(i) < n { s += o2[Int(i)]; i += p }
                if Double(s) > top + 1e-3 { top = Double(s); period = p; phase = Double(ph) }
            }
        }
        var out: [Double] = [], i = phase
        while Int(i) < n {
            var bi = Int(i), bv: Float = -1
            for k in max(0, Int(i) - 4)...min(n - 1, Int(i) + 4) where onset[k] > bv { bv = onset[k]; bi = k }
            out.append(Double(bi) / r)
            i += period
        }
        return (Int((60 * r / period).rounded()), out)
    }

    /// Instante u deste áudio corresponde a u + lag em `reference`.
    func sync(to reference: FilmAudioAnalysis) -> (lag: Double, confidence: Double, distinct: Double) {
        func feature(_ an: FilmAudioAnalysis) -> [Double] {
            var o = [Double](repeating: 0, count: an.db.count)
            for i in stride(from: 1, to: o.count, by: 1) { o[i] = Double(max(0, an.db[i] - an.db[i - 1])) + (an.db[i] - an.floor > 6 ? 0.25 : 0) }
            let m = o.reduce(0, +) / Double(max(1, o.count)), sd = sqrt(o.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(max(1, o.count)))
            return o.map { ($0 - m) / (sd > 0 ? sd : 1) }
        }
        let a = feature(reference), b = feature(self)
        guard !a.isEmpty, !b.isEmpty else { return (0, 0, 0) }
        var n = 1
        while n < a.count + b.count { n <<= 1 }
        var ar = a + [Double](repeating: 0, count: n - a.count), ai = [Double](repeating: 0, count: n)
        var br = b + [Double](repeating: 0, count: n - b.count), bi = ai
        Self.fft(&ar, &ai, 1); Self.fft(&br, &bi, 1)
        for i in 0..<n { let re = ar[i] * br[i] + ai[i] * bi[i], im = ai[i] * br[i] - ar[i] * bi[i]; ar[i] = re; ai[i] = im }
        Self.fft(&ar, &ai, -1)
        var best = -Double.infinity, lag = 0
        for k in -(b.count - 1)..<a.count { let v = ar[(k + n) % n] / Double(n); if v > best { best = v; lag = k } }
        var second = -Double.infinity
        for k in -(b.count - 1)..<a.count where abs(k - lag) > Int(Self.rate) { second = max(second, ar[(k + n) % n] / Double(n)) }
        return (Double(lag) / Self.rate, min(1, max(0, best / Double(max(1, min(a.count, b.count))) * 1.4)), second > 0 ? best / second : 2)
    }
    private static func fft(_ re: inout [Double], _ im: inout [Double], _ sign: Double) {
        let n = re.count
        re.withUnsafeMutableBufferPointer { re in im.withUnsafeMutableBufferPointer { im in
            var j = 0
            for i in 1..<max(1, n) { var bit = n >> 1; while j & bit != 0 { j ^= bit; bit >>= 1 }; j ^= bit; if i < j { re.swapAt(i, j); im.swapAt(i, j) } }
            var len = 2
            while len <= n {
                let w = -2 * Double.pi / Double(len) * sign, half = len / 2
                let cs = (0..<half).map { cos(w * Double($0)) }, sn = (0..<half).map { sin(w * Double($0)) }
                for i in stride(from: 0, to: n, by: len) {
                    for k in 0..<half {
                        let ur = re[i + k], ui = im[i + k], xr = re[i + k + half], xi = im[i + k + half]
                        let vr = xr * cs[k] - xi * sn[k], vi = xr * sn[k] + xi * cs[k]
                        re[i + k] = ur + vr; im[i + k] = ui + vi; re[i + k + half] = ur - vr; im[i + k + half] = ui - vi
                    }
                }
                len <<= 1
            }
        } }
    }

    static func read(_ url: URL) async throws -> FilmAudioAnalysis {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw MediaFailure.unsupported(url.lastPathComponent) }
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
                                                                          AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false])
        out.alwaysCopiesSampleData = false
        reader.add(out)
        guard reader.startReading() else { throw reader.error ?? MediaFailure.unsupported(url.lastPathComponent) }
        var x: [Float] = []
        while let s = out.copyNextSampleBuffer() {
            if Task.isCancelled { reader.cancelReading(); throw CancellationError() }
            guard let b = CMSampleBufferGetDataBuffer(s) else { continue }
            let n = CMBlockBufferGetDataLength(b) / 4, old = x.count
            // buracos na faixa viram silêncio
            let pts = CMSampleBufferGetPresentationTimeStamp(s).seconds, want = pts.isFinite ? Int(pts * sampleRate) : old
            if want > old + 800, want < old + Int(sampleRate) * 7200 { x.append(contentsOf: repeatElement(0, count: want - old)) }
            let base = x.count
            x.append(contentsOf: repeatElement(0, count: n))
            _ = x.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(b, atOffset: 0, dataLength: n * 4, destination: $0.baseAddress! + base * 4) }
        }
        if reader.status == .failed { throw reader.error ?? MediaFailure.unsupported(url.lastPathComponent) }
        return FilmAudioAnalysis(x)
    }
}

/// Análises guardadas por arquivo, uma de cada vez.
actor FilmAnalyzer {
    static let shared = FilmAnalyzer()
    private var done: [URL: FilmAudioAnalysis] = [:]
    private var failed: [URL: String] = [:]
    private var running: [URL: Task<FilmAudioAnalysis, Error>] = [:]
    private var last: Task<Void, Never>?

    func ready(_ url: URL) -> FilmAudioAnalysis? { done[url] }
    func audio(_ url: URL) async throws -> FilmAudioAnalysis {
        if let d = done[url] { return d }
        if let message = failed[url] { throw FilmFailure.message(message) }
        if let t = running[url] { return try await t.value }
        let previous = last
        let t = Task.detached(priority: .utility) { () throws -> FilmAudioAnalysis in
            await previous?.value
            return try await FilmAudioAnalysis.read(url)
        }
        running[url] = t
        last = Task { _ = try? await t.value }
        defer { running[url] = nil }
        do {
            let d = try await t.value
            done[url] = d
            return d
        } catch { if !(error is CancellationError) { failed[url] = error.localizedDescription }; throw error }
    }
}

enum FilmFailure: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let m) = self { return m } else { return nil } }
}

/// Movimento, nitidez, luz e centro do assunto.
enum FilmVision {
    struct Sample { var t, x, y, motion, sharp, bright: Double }

    /// Pixels reduzidos (96 de largura) em tons de cinza + cor de pele.
    private static func measure(_ image: CGImage, _ previous: inout [Float]?, _ t: Double) -> Sample {
        let W = 96, H = max(24, min(200, Int((96 * Double(image.height) / Double(max(1, image.width))).rounded())))
        var px = [UInt8](repeating: 0, count: W * H * 4)
        px.withUnsafeMutableBytes { b in
            guard let c = CGContext(data: b.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: FilmColor.space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
            c.interpolationQuality = .medium
            c.draw(image, in: CGRect(x: 0, y: 0, width: W, height: H))
        }
        var lum = [Float](repeating: 0, count: W * H), bright: Float = 0
        for i in 0..<(W * H) { lum[i] = Float(px[4 * i]) * 0.299 + Float(px[4 * i + 1]) * 0.587 + Float(px[4 * i + 2]) * 0.114; bright += lum[i] }
        var sx: Float = 0, sy: Float = 0, sw: Float = 0, motion: Float = 0, sharp: Float = 0
        for y in 1..<(H - 1) {
            for x in 1..<(W - 1) {
                let i = y * W + x, edge = hypotf(lum[i + 1] - lum[i - 1], lum[i + W] - lum[i - W])
                sharp += edge
                let diff = previous.map { $0.count == lum.count ? abs(lum[i] - $0[i]) : 0 } ?? 0
                motion += diff
                let r = Int(px[4 * i]), g = Int(px[4 * i + 1]), b = Int(px[4 * i + 2])
                let skin: Float = r > 95 && g > 40 && b > 20 && r > g && r > b && r - min(g, b) > 15 && abs(r - g) > 15 ? 60 : 0
                let w = (edge * 0.6 + diff * 2.2 + skin) * (1 - 0.35 * hypotf((Float(x) / Float(W) - 0.5) * 2, (Float(y) / Float(H) - 0.5) * 2) / 1.42)
                sx += Float(x) * w; sy += Float(y) * w; sw += w
            }
        }
        previous = lum
        let n = Double(W * H)
        return Sample(t: t, x: sw > 0 ? Double(sx / sw) / Double(W) : 0.5, y: sw > 0 ? Double(sy / sw) / Double(H) : 0.5, motion: Double(motion) / n, sharp: Double(sharp) / n, bright: Double(bright) / n)
    }

    /// Rostos primeiro; depois a área que mais chama atenção (Vision).
    static func subject(_ image: CGImage) -> CGPoint? {
        let handler = VNImageRequestHandler(cgImage: image)
        let faces = VNDetectFaceRectanglesRequest(), sal = VNGenerateAttentionBasedSaliencyImageRequest()
        try? handler.perform([faces])
        if let f = faces.results, !f.isEmpty {
            var x = 0.0, y = 0.0, w = 0.0
            for r in f { let a = Double(r.boundingBox.width * r.boundingBox.height); x += Double(r.boundingBox.midX) * a; y += Double(r.boundingBox.midY) * a; w += a }
            if w > 0 { return CGPoint(x: x / w, y: 1 - y / w) }
        }
        try? handler.perform([sal])
        guard let r = sal.results?.first else { return nil }
        if let p = peak(r.pixelBuffer) { return p }
        guard let best = r.salientObjects?.max(by: { $0.confidence < $1.confidence }) else { return nil }
        return CGPoint(x: best.boundingBox.midX, y: 1 - best.boundingBox.midY)
    }
    /// Centro da mancha mais forte do mapa de atenção: a caixa do Vision costuma ser larga demais para um corte 9:16.
    private static func peak(_ b: CVPixelBuffer) -> CGPoint? {
        guard CVPixelBufferGetPixelFormatType(b) == kCVPixelFormatType_OneComponent32Float else { return nil }
        CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(b) else { return nil }
        let W = CVPixelBufferGetWidth(b), H = CVPixelBufferGetHeight(b), row = CVPixelBufferGetBytesPerRow(b)
        func v(_ x: Int, _ y: Int) -> Float { base.loadUnaligned(fromByteOffset: y * row + x * 4, as: Float.self) }
        var top: Float = 0
        for y in 0..<H { for x in 0..<W { top = max(top, v(x, y)) } }
        guard top > 0.05 else { return nil }
        var sx = 0.0, sy = 0.0, sw = 0.0
        for y in 0..<H { for x in 0..<W { let k = v(x, y) / top; if k > 0.6 { let w = Double(k * k); sx += (Double(x) + 0.5) * w; sy += (Double(y) + 0.5) * w; sw += w } } }
        return sw > 0 ? CGPoint(x: sx / sw / Double(W), y: sy / sw / Double(H)) : nil
    }

    static func scan(_ url: URL, from: Double, to: Double, step: Double, subjects: Bool, progress: @Sendable (Double) -> Void = { _ in }) async throws -> [Sample] {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = subjects ? CGSize(width: 480, height: 480) : CGSize(width: 192, height: 192)
        gen.requestedTimeToleranceBefore = CMTime(seconds: step / 2, preferredTimescale: 600); gen.requestedTimeToleranceAfter = gen.requestedTimeToleranceBefore
        let times = stride(from: from, through: max(from, to - 0.05), by: max(0.1, step)).map { CMTime(seconds: $0, preferredTimescale: 600) }
        var out: [Sample] = [], previous: [Float]?
        for await r in gen.images(for: times) {
            try Task.checkCancellation()
            guard let img = try? r.image else { continue }
            var s = measure(img, &previous, r.requestedTime.seconds)
            if subjects, let p = subject(img) { s.x = p.x; s.y = p.y }
            out.append(s)
            progress((s.t - from) / max(step, to - from))
        }
        return out.sorted { $0.t < $1.t }
    }

    /// Trajetória calma do assunto, para o reenquadramento.
    static func path(_ samples: [Sample], k: Double = 0.18) -> [FilmTrackPoint] {
        var out = samples.map { FilmTrackPoint(t: $0.t, x: $0.x, y: $0.y) }
        for _ in 0..<2 {
            guard var vx = out.first?.x, var vy = out.first?.y else { return [] }
            for i in out.indices { vx += (out[i].x - vx) * k; vy += (out[i].y - vy) * k; out[i].x = vx; out[i].y = vy }
            out.reverse()
        }
        return out.map { FilmTrackPoint(t: ($0.t * 100).rounded() / 100, x: ($0.x * 1000).rounded() / 1000, y: ($0.y * 1000).rounded() / 1000) }
    }
    static func photoTrack(_ url: URL) -> [FilmTrackPoint] {
        guard let img = FilmPhotos.load(url, side: 640) else { return [] }
        var none: [Float]?
        let s = measure(img, &none, 0), p = subject(img) ?? CGPoint(x: s.x, y: s.y)
        return [FilmTrackPoint(t: 0, x: p.x, y: p.y)]
    }

    /// Melhores momentos: movimento, nitidez, luz e som, em ordem cronológica.
    static func highlights(_ url: URL, from: Double, to: Double, segment: Double, count: Int, progress: @Sendable (Double) -> Void = { _ in }) async throws -> [ClosedRange<Double>] {
        let len = to - from
        guard len > segment * 1.15, count > 0 else { return [from...min(to, from + max(segment, len))] }
        let step = max(0.5, len / 60)
        let s = try await scan(url, from: from, to: to, step: step, subjects: false, progress: progress)
        guard !s.isEmpty else { return [from...min(to, from + segment)] }
        let audio = try? await FilmAnalyzer.shared.audio(url)
        func z(_ v: [Double]) -> [Double] {
            let m = v.reduce(0, +) / Double(v.count)
            let sum = v.reduce(0.0) { acc, x in acc + (x - m) * (x - m) }
            let sd = sqrt(sum / Double(v.count))
            return v.map { ($0 - m) / (sd > 0 ? sd : 1) }
        }
        let zm = z(s.map(\.motion)), zs = z(s.map(\.sharp))
        let score = s.indices.map { (i: Int) -> Double in
            var v = zm[i] * 0.45 + zs[i] * 0.35
            v += (audio?.activity(at: s[i].t) ?? 0) * 0.6
            if s[i].bright < 28 { v -= 2 }
            if s[i].bright > 245 { v -= 1 }
            return v
        }
        let win = max(1, Int((segment / step).rounded()))
        var cand: [(Double, Double, Double)] = []
        for i in stride(from: 0, through: s.count - win, by: 1) {
            let a = min(s[i].t, to - segment)
            cand.append((a, min(to, a + segment), score[i..<(i + win)].reduce(0, +) / Double(win)))
        }
        var picked: [(Double, Double)] = []
        for c in cand.sorted(by: { $0.2 > $1.2 }) where picked.count < count {
            if picked.contains(where: { c.0 < $0.1 + segment * 0.3 && c.1 > $0.0 - segment * 0.3 }) { continue }
            picked.append((c.0, c.1))
        }
        return picked.sorted { $0.0 < $1.0 }.map { $0.0...$0.1 }
    }
}
