import Accelerate
import CoreML
import Foundation
import os

/// Separação em 4 stems com a rede HTDemucs (Meta, licença MIT) incluída no app, em Core ML.
/// Roda no aparelho, sem internet. A rede recebe e devolve espectro e onda já normalizados; o resto é feito aqui.
final class NeuralSeparator {
    enum Failure: LocalizedError {
        case missing, memory, output
        var errorDescription: String? {
            switch self {
            case .missing: L("O modelo de separação não está nesta instalação.")
            case .memory: L("Falta memória livre para a rede neural. Feche outros apps e tente de novo.")
            case .output: L("A rede neural não terminou a separação.")
            }
        }
    }
    static let rate = 44100.0, size = 343_980, frames = 336, bins = 2048, fft = 4096, hop = 1024
    /// Ordem das saídas da rede.
    static let order: [StemPart] = [.drums, .bass, .other, .vocals]
    static var url: URL? { Bundle.main.url(forResource: "HTDemucs", withExtension: "mlmodelc") }
    static var available: Bool { url != nil }

    private let model: MLModel
    private let spec: MLMultiArray, wave: MLMultiArray
    private let window: [Float], setup: vDSP.FFT<DSPSplitComplex>

    init(_ url: URL, units: MLComputeUnits) throws {
        let c = MLModelConfiguration(); c.computeUnits = units
        model = try MLModel(contentsOf: url, configuration: c)
        spec = try MLMultiArray(shape: [1, 4, NSNumber(value: Self.bins), NSNumber(value: Self.frames)], dataType: .float32)
        wave = try MLMultiArray(shape: [1, 2, NSNumber(value: Self.size)], dataType: .float32)
        window = (0..<Self.fft).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(Self.fft))) }
        guard let f = vDSP.FFT(log2n: 12, radix: .radix2, ofType: DSPSplitComplex.self) else { throw Failure.output }
        setup = f
    }

    /// Um trecho de `size` amostras por lado → 4 canais × 2 lados, na ordem de `order`.
    func run(_ x: [[Float]]) throws -> [[Float]] {
        let N = Self.size, T = Self.frames, F = Self.bins, n = Self.fft
        // Espectro: quadro i começa em i·1024 − 1536, com as bordas espelhadas.
        let sp = spec.dataPointer.assumingMemoryBound(to: Float.self), wv = wave.dataPointer.assumingMemoryBound(to: Float.self)
        for ch in 0..<2 {
            x[ch].withUnsafeBufferPointer { src in
                DispatchQueue.concurrentPerform(iterations: T) { t in
                    let start = t * Self.hop - 1536
                    var a = [Float](repeating: 0, count: n), re = [Float](repeating: 0, count: n / 2), im = re
                    for k in 0..<n { var i = start + k; if i < 0 { i = -i }; if i >= N { i = 2 * (N - 1) - i }; a[k] = src[i] * window[k] }
                    re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { m in
                        var z = DSPSplitComplex(realp: r.baseAddress!, imagp: m.baseAddress!)
                        a.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &z, 1, vDSP_Length(n / 2)) }
                        setup.forward(input: z, output: &z)
                    } }
                    im[0] = 0   // a frequência de Nyquist não entra na rede
                    let s: Float = 0.5 / 64
                    for f in 0..<F { sp[((ch * 2) * F + f) * T + t] = re[f] * s; sp[((ch * 2 + 1) * F + f) * T + t] = im[f] * s }
                }
            }
            x[ch].withUnsafeBufferPointer { wv.advanced(by: ch * N).update(from: $0.baseAddress!, count: N) }
        }
        let (sm, sd) = Self.normalize(sp, 4 * F * T), (wm, wd) = Self.normalize(wv, 2 * N)
        let out = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["spec": spec, "wave": wave]))
        guard let os = out.featureValue(for: "outSpec")?.multiArrayValue, let ow = out.featureValue(for: "outWave")?.multiArrayValue else { throw Failure.output }
        var res = [[Float]](repeating: [], count: 8)
        let S = try Self.flat(os), W = try Self.flat(ow)
        guard S.count == 16 * F * T, W.count == 8 * N else { throw Failure.output }
        for c in 0..<8 {
            // Volta do espectro por soma de janelas; a soma dos quadrados da janela é sempre 1,5.
            var y = [Float](repeating: 0, count: N + 2 * n)
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: 8) { part in
                var mine = [Float](repeating: 0, count: N + 2 * n), a = [Float](repeating: 0, count: n), re = [Float](repeating: 0, count: n / 2), im = re
                let g: Float = 64 / Float(n) / 1.5
                for t in stride(from: part, to: T, by: 8) {
                    for f in 0..<F { re[f] = (S[((c * 2) * F + f) * T + t] * sd + sm) * g; im[f] = (S[((c * 2 + 1) * F + f) * T + t] * sd + sm) * g }
                    im[0] = 0
                    re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { m in
                        var z = DSPSplitComplex(realp: r.baseAddress!, imagp: m.baseAddress!)
                        setup.inverse(input: z, output: &z)
                        a.withUnsafeMutableBytes { vDSP_ztoc(&z, 1, $0.bindMemory(to: DSPComplex.self).baseAddress!, 2, vDSP_Length(n / 2)) }
                    } }
                    let at = t * Self.hop - 1536 + n
                    for k in 0..<n { mine[at + k] += a[k] * window[k] }
                }
                lock.lock(); vDSP.add(y, mine, result: &y); lock.unlock()
            }
            var o = [Float](repeating: 0, count: N)
            for i in 0..<N { o[i] = y[n + i] + W[c * N + i] * wd + wm }
            guard o[N / 2].isFinite, vDSP.sumOfSquares(o).isFinite else { throw Failure.output }
            res[c] = o
        }
        return res
    }
    /// Média 0 e desvio 1, como o Demucs faz antes da rede.
    private static func normalize(_ p: UnsafeMutablePointer<Float>, _ n: Int) -> (Float, Float) {
        var s = 0.0, q = 0.0; let B = 4096
        for i in stride(from: 0, to: n, by: B) { var v: Float = 0; vDSP_sve(p + i, 1, &v, vDSP_Length(min(B, n - i))); s += Double(v) }
        let m = s / Double(n); var neg = Float(-m); vDSP_vsadd(p, 1, &neg, p, 1, vDSP_Length(n))
        for i in stride(from: 0, to: n, by: B) { var v: Float = 0; vDSP_svesq(p + i, 1, &v, vDSP_Length(min(B, n - i))); q += Double(v) }
        let d = Float((q / Double(n - 1)).squareRoot()); var k = 1 / (1e-5 + d); vDSP_vsmul(p, 1, &k, p, 1, vDSP_Length(n))
        return (Float(m), d)
    }
    /// A saída pode vir com linhas espaçadas (GPU) e em 16 bits.
    private static func flat(_ a: MLMultiArray) throws -> [Float] {
        let sh = a.shape.map(\.intValue), st = a.strides.map(\.intValue), w = sh.last ?? 0, rows = a.count / max(1, w)
        guard w > 0, st.last == 1, a.dataType == .float32 || a.dataType == .float16 else { throw Failure.output }
        var o = [Float](repeating: 0, count: a.count)
        a.withUnsafeBytes { raw in o.withUnsafeMutableBufferPointer { d in
            for r in 0..<rows {
                var k = r, off = 0
                for i in stride(from: sh.count - 2, through: 0, by: -1) { off += (k % sh[i]) * st[i]; k /= sh[i] }
                if a.dataType == .float32 { memcpy(d.baseAddress! + r * w, raw.baseAddress! + off * 4, w * 4) }
                else {
                    var s = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: raw.baseAddress! + off * 2), height: 1, width: vImagePixelCount(w), rowBytes: w * 2), t = vImage_Buffer(data: d.baseAddress! + r * w, height: 1, width: vImagePixelCount(w), rowBytes: w * 4)
                    vImageConvert_Planar16FtoPlanarF(&s, &t, 0)
                }
            }
        } }
        return o
    }
}

extension NeuralSeparator {
    /// Lugares para rodar, do mais rápido ao mais econômico, conforme a memória livre.
    /// Se o sistema fechou o app no meio de uma separação, a GPU é pulada na próxima vez.
    private static func plans() -> [(MLComputeUnits, String)] {
        var l: [(MLComputeUnits, String)] = []
        #if targetEnvironment(simulator) || !os(iOS)
        l = [(.cpuOnly, "cpu")]
        #else
        let free = os_proc_available_memory()
        // Medido no Mac: cerca de 3,4 GB na GPU e 0,7 GB na CPU.
        if free > 5_000_000_000 { l.append((.cpuAndGPU, "gpu")) }
        if free > 1_000_000_000 { l.append((.cpuOnly, "cpu")) }
        #endif
        if UserDefaults.standard.string(forKey: "neural.running") == "gpu" { l.removeAll { $0.1 == "gpu" } }
        return l
    }

    /// Separa o arquivo inteiro em fluxo. `orig` guarda o original decodificado na taxa dele.
    static func separate(_ url: URL, into dir: URL, four: Bool, model: URL? = url, progress: (Double) -> Void) throws -> VocalStems {
        guard let file = model else { throw Failure.missing }
        let todo = plans(); guard !todo.isEmpty else { throw Failure.memory }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func at(_ n: String) -> URL { dir.appendingPathComponent(n + ".caf") }
        let B = 8192, a = MusicFloats(B), b = MusicFloats(B), c = MusicFloats(B), d = MusicFloats(B)
        let src = try MusicDecoder.open(url), whole = at("inteira"), same = src.sampleRate == rate, work = same ? whole : at("inteira-44")
        let wanted: [StemPart] = four ? [.vocals, .drums, .bass] : [.vocals]
        defer { for f in [whole, at("inteira-44")] + wanted.map({ at($0.rawValue + "-44") }) { try? FileManager.default.removeItem(at: f) } }
        var total: Int64 = 0
        do {
            let w = try MusicFileWriter(whole, rate: src.sampleRate, format: .float), stereo = src.channels > 1
            while true { try Task.checkCancellation(); let n = try src.read(a.p, b.p, count: B); if n == 0 { break }; try w.write(a.p, stereo ? b.p : a.p, n); total += Int64(n) }
            w.close()
        }
        guard total > 0 else { throw MusicFormatError.empty }
        if !same { try resample(whole, to: work, rate, length: nil) }
        progress(0.03)

        var last: Error = Failure.output, done = false
        for (units, name) in todo {
            do {
                UserDefaults.standard.set(name, forKey: "neural.running"); UserDefaults.standard.synchronize()
                defer { UserDefaults.standard.removeObject(forKey: "neural.running") }
                try pass(NeuralSeparator(file, units: units), work, wanted.map { ($0, at($0.rawValue + (same ? "" : "-44"))) }) { progress(0.03 + 0.87 * $0) }
                done = true; break
            } catch is CancellationError { throw CancellationError() } catch { last = error }
        }
        guard done else { throw last }
        if !same { for p in wanted { try resample(at(p.rawValue + "-44"), to: at(p.rawValue), src.sampleRate, length: total) } }

        // O que sobra do original é o instrumental (e os outros instrumentos): a soma dos canais é sempre a música inteira.
        let x = try AudioFileSource(url: whole), parts = try wanted.map { try AudioFileSource(url: at($0.rawValue)) }
        let iw = try MusicFileWriter(at("instrumental"), rate: src.sampleRate, format: .float), ow = four ? try MusicFileWriter(at(StemPart.other.rawValue), rate: src.sampleRate, format: .float) : nil
        while true {
            try Task.checkCancellation()
            let n = try x.read(a.p, b.p, count: B); if n == 0 { break }
            for (k, f) in parts.enumerated() {
                var got = 0
                while got < n { let m = try f.read(c.p + got, d.p + got, count: n - got); if m == 0 { break }; got += m }
                for i in 0..<got { a.p[i] -= c.p[i]; b.p[i] -= d.p[i] }
                if k == 0 { try iw.write(a.p, b.p, n) }
            }
            try ow?.write(a.p, b.p, n)
        }
        iw.close(); ow?.close(); progress(1)
        var s = VocalStems(instrumental: at("instrumental"), vocals: at(StemPart.vocals.rawValue), sampleRate: src.sampleRate, length: total)
        if four { for p in [StemPart.drums, .bass, .other] { s.parts[p] = at(p.rawValue) } }
        s.neural = true
        return s
    }

    /// Trechos de 7,8 s com 25% de sobreposição e peso triangular, como no Demucs.
    private static func pass(_ net: NeuralSeparator, _ url: URL, _ out: [(StemPart, URL)], progress: (Double) -> Void) throws {
        let f = try AudioFileSource(url: url), total = Int(f.length), step = size * 3 / 4, half = size / 2
        let weight = (0..<size).map { Float($0 < half ? $0 + 1 : size - $0) / Float(half) }
        let files = try out.map { (order.firstIndex(of: $0.0)!, try MusicFileWriter($0.1, rate: rate, format: .float)) }
        var starts = Array(stride(from: 0, to: max(1, total), by: step))
        if let i = starts.firstIndex(where: { $0 + size >= total }) { starts = Array(starts[...i]); if total > size { starts[i] = total - size } }
        var sum = files.map { _ in [[Float]](repeating: [Float](repeating: 0, count: size), count: 2) }, w = [Float](repeating: 0, count: size)
        let a = MusicFloats(8192), b = MusicFloats(8192)
        for (k, s) in starts.enumerated() {
            try Task.checkCancellation()
            try autoreleasepool {
                var x = [[Float]](repeating: [Float](repeating: 0, count: size), count: 2), n = 0
                try f.seek(to: Int64(s))
                while n < size { let m = try f.read(a.p, b.p, count: min(8192, size - n)); if m == 0 { break }; for i in 0..<m { x[0][n + i] = a.p[i]; x[1][n + i] = b.p[i] }; n += m }
                let silent = vDSP.maximumMagnitude(x[0]) < 1e-5 && vDSP.maximumMagnitude(x[1]) < 1e-5
                if !silent {
                    let y = try net.run(x)
                    for (j, o) in files.enumerated() { for c in 0..<2 { vDSP.add(sum[j][c], vDSP.multiply(y[o.0 * 2 + c], weight), result: &sum[j][c]) } }
                }
                vDSP.add(w, weight, result: &w)
            }
            // Grava o que nenhum trecho seguinte vai mudar.
            let next = k + 1 < starts.count ? starts[k + 1] : min(total, s + size), n = next - s
            for (j, o) in files.enumerated() {
                for c in 0..<2 { for i in 0..<n { sum[j][c][i] /= w[i] } }
                for i in stride(from: 0, to: n, by: 8192) { try sum[j][0].withUnsafeBufferPointer { l in try sum[j][1].withUnsafeBufferPointer { r in try o.1.write(l.baseAddress! + i, r.baseAddress! + i, min(8192, n - i)) } } }
                for c in 0..<2 { sum[j][c].removeFirst(n); sum[j][c] += [Float](repeating: 0, count: n) }
            }
            w.removeFirst(n); w += [Float](repeating: 0, count: n)
            progress(Double(k + 1) / Double(starts.count))
        }
        files.forEach { $0.1.close() }
    }

    private static func resample(_ from: URL, to: URL, _ rate: Double, length: Int64?) throws {
        let f = try AudioFileSource(url: from), rs = try MusicResampler(from: f.sampleRate, to: rate), w = try MusicFileWriter(to, rate: rate, format: .float)
        let B = 8192, a = MusicFloats(B), b = MusicFloats(B); var n = 0, done: Int64 = 0
        while length.map({ done < $0 }) ?? true {
            try Task.checkCancellation()
            n = try rs.pull(a.p, b.p, count: B) { try f.read($0, $1, count: $2) }; if n == 0 { break }
            if let length { n = min(n, Int(length - done)) }
            try w.write(a.p, b.p, n); done += Int64(n)
        }
        w.close()
    }
}
