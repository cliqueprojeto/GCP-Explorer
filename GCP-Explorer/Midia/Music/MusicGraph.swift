import AVFoundation
import CoreAudio
import Foundation

/// Grafo de saída: núcleo de render → (tom e andamento) → mixer. Sem AVAudioSession, testável fora do app.
final class MusicGraph {
    let engine = AVAudioEngine()
    let core: MusicRenderCore
    let hifi: Bool
    private let pitch = AVAudioUnitTimePitch()
    private let node: AVAudioSourceNode

    init(rate: Double, hifi: Bool) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else { throw MusicFormatError.empty }
        let core = MusicRenderCore(rate: rate)
        self.core = core; self.hifi = hifi
        node = AVAudioSourceNode(format: format) { silence, _, frames, list in
            let abl = UnsafeMutableAudioBufferListPointer(list)
            guard abl.count >= 2, let l = abl[0].mData?.assumingMemoryBound(to: Float.self), let r = abl[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let got = core.render(l, r, count: Int(frames))
            silence.pointee = ObjCBool(got == 0 && core.idleTail)
            return noErr
        }
        engine.attach(node)
        if hifi { engine.connect(node, to: engine.mainMixerNode, format: format) }
        else {
            engine.attach(pitch)
            pitch.bypass = true; pitch.overlap = 16
            engine.connect(node, to: pitch, format: format)
            engine.connect(pitch, to: engine.mainMixerNode, format: format)
        }
    }

    /// Andamento 0,5…1,5 e tom em semitons (−6…+6), independentes.
    func set(tempo: Double, semitones: Double) {
        guard !hifi else { return }
        pitch.rate = Float(max(0.25, min(2, tempo)))
        pitch.pitch = Float(max(-12, min(12, semitones)) * 100)
        pitch.bypass = abs(tempo - 1) < 0.001 && abs(semitones) < 0.001
    }
    func start() throws {
        core.setFadeOut(false); core.stream.startFilling()
        if !engine.isRunning { engine.prepare(); try engine.start() }
    }
    /// Desce o volume antes de parar, para não estalar.
    func pause() async {
        core.setFadeOut(true)
        try? await Task.sleep(for: .milliseconds(45))
        guard !Task.isCancelled else { return }
        engine.pause(); core.stream.stopFilling()
    }
    func close() { engine.stop(); core.stream.stopFilling() }
}
