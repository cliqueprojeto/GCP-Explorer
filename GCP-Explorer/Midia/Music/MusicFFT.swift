import Accelerate
import Foundation

/// FFT real (potência de 2) com espectro desempacotado: `re`/`im` têm n/2+1 posições.
/// Não aloca depois de criada: pode ser usada no render de áudio.
final class MusicFFT {
    let n: Int
    let half: Int
    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private let pr: UnsafeMutablePointer<Float>
    private let pi: UnsafeMutablePointer<Float>

    init(_ n: Int) {
        precondition(n > 3 && n.nonzeroBitCount == 1)
        self.n = n; half = n / 2
        log2n = vDSP_Length(n.trailingZeroBitCount)
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        pr = .allocate(capacity: half); pr.initialize(repeating: 0, count: half)
        pi = .allocate(capacity: half); pi.initialize(repeating: 0, count: half)
    }
    deinit { vDSP_destroy_fftsetup(setup); pr.deallocate(); pi.deallocate() }

    func forward(_ x: UnsafePointer<Float>, re: UnsafeMutablePointer<Float>, im: UnsafeMutablePointer<Float>) {
        var split = DSPSplitComplex(realp: pr, imagp: pi)
        x.withMemoryRebound(to: DSPComplex.self, capacity: half) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half)) }
        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
        var s: Float = 0.5
        vDSP_vsmul(pr, 1, &s, re, 1, vDSP_Length(half))
        vDSP_vsmul(pi, 1, &s, im, 1, vDSP_Length(half))
        re[half] = im[0]; im[half] = 0; im[0] = 0
    }

    func inverse(re: UnsafePointer<Float>, im: UnsafePointer<Float>, out: UnsafeMutablePointer<Float>) {
        var s: Float = 1 / Float(n)
        vDSP_vsmul(re, 1, &s, pr, 1, vDSP_Length(half))
        vDSP_vsmul(im, 1, &s, pi, 1, vDSP_Length(half))
        pi[0] = re[half] * s
        var split = DSPSplitComplex(realp: pr, imagp: pi)
        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_INVERSE))
        out.withMemoryRebound(to: DSPComplex.self, capacity: half) { vDSP_ztoc(&split, 1, $0, 2, vDSP_Length(half)) }
    }
}

/// Vetor de Float de tamanho fixo, sem verificação de limites nem contagem de referência no render.
final class MusicFloats {
    let p: UnsafeMutablePointer<Float>
    let count: Int
    init(_ count: Int) {
        self.count = count
        p = .allocate(capacity: count); p.initialize(repeating: 0, count: count)
    }
    deinit { p.deallocate() }
    func clear() { p.update(repeating: 0, count: count) }
}
