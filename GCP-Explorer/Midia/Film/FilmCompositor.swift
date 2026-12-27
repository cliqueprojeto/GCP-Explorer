import AVFoundation
import CoreImage

/// Projeto em uso pelo compositor: edições visuais trocam só esta caixa, sem remontar a linha do tempo.
final class FilmSceneBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: FilmScene
    init(_ s: FilmScene) { current = s }
    var scene: FilmScene {
        get { lock.lock(); defer { lock.unlock() }; return current }
        set { lock.lock(); current = newValue; lock.unlock() }
    }
}

final class FilmInstruction: NSObject, AVVideoCompositionInstructionProtocol {
    let timeRange: CMTimeRange
    let enablePostProcessing = true
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let box: FilmSceneBox
    /// Faixas A e B (clipes pares e ímpares).
    let tracks: [CMPersistentTrackID]
    init(_ range: CMTimeRange, required: [CMPersistentTrackID], tracks: [CMPersistentTrackID], box: FilmSceneBox) {
        timeRange = range; self.tracks = tracks; self.box = box
        requiredSourceTrackIDs = required.map { NSNumber(value: $0) }
    }
}

/// Pinta cada quadro do filme; o mesmo código serve à prévia e à exportação.
final class FilmCompositor: NSObject, AVVideoCompositing {
    private let queue = DispatchQueue(label: "film.compositor", qos: .userInteractive)
    private let lock = NSLock()
    private var generation = 0
    private var renderer: FilmRenderer?

    var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA], kCVPixelBufferMetalCompatibilityKey as String: true]
    }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferMetalCompatibilityKey as String: true]
    }
    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}
    private var current: Int { lock.lock(); defer { lock.unlock() }; return generation }
    func cancelAllPendingVideoCompositionRequests() { lock.lock(); generation += 1; lock.unlock() }

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        let mine = current
        queue.async { [self] in
            autoreleasepool {
                guard mine == current else { request.finishCancelledRequest(); return }
                guard let job = request.videoCompositionInstruction as? FilmInstruction, let out = request.renderContext.newPixelBuffer() else {
                    request.finish(with: FilmFailure.message(L("Não foi possível montar o quadro do filme."))); return
                }
                let size = CGSize(width: CVPixelBufferGetWidth(out), height: CVPixelBufferGetHeight(out))
                if renderer?.size != size { renderer = FilmRenderer(size: size) }
                guard let renderer else { return }
                let img = renderer.frame(job.box.scene, at: request.compositionTime.seconds) { slot in
                    request.sourceFrame(byTrackID: job.tracks[slot.index % 2]).map { CIImage(cvPixelBuffer: $0, options: [.colorSpace: NSNull()]) }
                }
                FilmRenderer.context.render(img, to: out, bounds: CGRect(origin: .zero, size: size), colorSpace: nil)
                CVBufferSetAttachment(out, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
                CVBufferSetAttachment(out, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
                CVBufferSetAttachment(out, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
                request.finish(withComposedVideoFrame: out)
            }
        }
    }
}
