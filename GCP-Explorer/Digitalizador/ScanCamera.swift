import AVFoundation
import SwiftUI
import Vision

/// Câmera ao vivo: acompanha a página quadro a quadro e fotografa sozinha quando ela fica parada.
final class ScanCamera: NSObject, ObservableObject, @unchecked Sendable, AVCaptureVideoDataOutputSampleBufferDelegate, AVCapturePhotoCaptureDelegate {
    enum State { case waiting, running, denied, missing }
    enum Hint: String { case searching = "Procurando o documento", closer = "Aproxime um pouco", hold = "Segure firme", next = "Vire a página", manual = "Toque no botão para fotografar" }
    @MainActor @Published private(set) var state = State.waiting
    @MainActor @Published private(set) var hint = Hint.searching
    /// 0 a 1: quanto falta para a captura automática.
    @MainActor @Published private(set) var steady = 0.0
    @MainActor @Published private(set) var shooting = false
    @MainActor @Published private(set) var hasTorch = false
    @MainActor @Published var auto = UserDefaults.standard.object(forKey: "scan.auto") as? Bool ?? true { didSet { UserDefaults.standard.set(auto, forKey: "scan.auto"); let a = auto; queue.async { self.automatic = a; self.since = nil } } }
    @MainActor @Published var torch = false { didSet { light(torch) } }
    let session = AVCaptureSession(), queue = DispatchQueue(label: "gcp.scan")
    @MainActor var taken: (Data) -> Void = { _ in }
    @MainActor var failed: (Error) -> Void = { _ in }
    @MainActor var showing: (ScanQuad?, CGSize) -> Void = { _, _ in }
    private let video = AVCaptureVideoDataOutput(), photo = AVCapturePhotoOutput()
    private var device: AVCaptureDevice?, ready = false, automatic = true, busy = false
    private var frame = 0, last: ScanQuad?, since: Date?, lost = 0, shot: ScanQuad?, shotAt = Date.distantPast

    @MainActor func start() {
        automatic = auto
        guard let d = AVCaptureDevice.default(.builtInDualWideCamera, for: .video, position: .back) ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else { state = .missing; return }
        Task {
            guard await AVCaptureDevice.requestAccess(for: .video) else { state = .denied; return }
            hasTorch = d.hasTorch
            queue.async { [self] in setup(d); if ready, !session.isRunning { session.startRunning() }; let ok = ready; Task { @MainActor in self.state = ok ? .running : .missing } }
        }
    }
    func stop() { queue.async { [self] in if session.isRunning { session.stopRunning() }; last = nil; since = nil; shot = nil; busy = false }; Task { @MainActor in steady = 0; shooting = false; if torch { torch = false } } }
    private func setup(_ d: AVCaptureDevice) {
        guard !ready, let input = try? AVCaptureDeviceInput(device: d) else { return }
        session.beginConfiguration(); defer { session.commitConfiguration() }
        session.sessionPreset = .photo
        guard session.canAddInput(input), session.canAddOutput(video), session.canAddOutput(photo) else { return }
        session.addInput(input); session.addOutput(video); session.addOutput(photo)
        video.alwaysDiscardsLateVideoFrames = true; video.setSampleBufferDelegate(self, queue: queue); photo.maxPhotoQualityPrioritization = .quality
        if let m = d.activeFormat.supportedMaxPhotoDimensions.filter({ Int($0.width) * Int($0.height) <= 13_000_000 }).max(by: { $0.width < $1.width }) { photo.maxPhotoDimensions = m }
        if (try? d.lockForConfiguration()) != nil {
            if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
            if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
            d.unlockForConfiguration()
        }
        device = d; ready = true
    }
    /// Quadro, prévia e foto giram juntos com o iPad.
    func rotate(_ angle: CGFloat) { queue.async { [self] in for c in [video.connection(with: .video), photo.connection(with: .video)].compactMap({ $0 }) where c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }; last = nil; since = nil } }
    private func light(_ on: Bool) { queue.async { [self] in guard let d = device, d.hasTorch, (try? d.lockForConfiguration()) != nil else { return }; d.torchMode = on ? .on : .off; d.unlockForConfiguration() } }
    func focus(_ p: CGPoint) { queue.async { [self] in guard let d = device, (try? d.lockForConfiguration()) != nil else { return }; if d.isFocusPointOfInterestSupported { d.focusPointOfInterest = p; d.focusMode = .continuousAutoFocus }; if d.isExposurePointOfInterestSupported { d.exposurePointOfInterest = p; d.exposureMode = .continuousAutoExposure }; d.unlockForConfiguration() } }
    func shoot() {
        queue.async { [self] in
            guard ready, !busy, session.isRunning else { return }; busy = true
            let s = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg]); s.photoQualityPrioritization = .quality; s.maxPhotoDimensions = photo.maxPhotoDimensions; s.flashMode = .off
            photo.capturePhoto(with: s, delegate: self); Task { @MainActor in self.shooting = true }
        }
    }
    func photoOutput(_ o: AVCapturePhotoOutput, didFinishProcessingPhoto p: AVCapturePhoto, error: Error?) {
        let d = p.fileDataRepresentation()
        queue.async { [self] in busy = false; shot = last; shotAt = Date(); since = nil }
        Task { @MainActor in shooting = false; steady = 0; if let d { taken(d) } else { failed(error ?? CocoaError(.fileReadUnknown)) } }
    }
    func captureOutput(_ o: AVCaptureOutput, didOutput b: CMSampleBuffer, from c: AVCaptureConnection) {
        frame += 1
        guard frame % 3 == 0, !busy, let px = CMSampleBufferGetImageBuffer(b) else { return }
        let size = CGSize(width: CVPixelBufferGetWidth(px), height: CVPixelBufferGetHeight(px)), found = ScanEngine.detect(VNImageRequestHandler(cvPixelBuffer: px))
        var hint = Hint.searching, part = 0.0, fire = false
        if let q = found {
            lost = 0; let moved = last.map { q.distance($0) } ?? 1
            last = moved < 0.06 ? last?.mixed(q, 0.5) : q
            // Depois de uma foto, só repete quando a cena muda: a mesma página não sai duas vezes.
            if let s = shot, q.distance(s) > 0.10 { shot = nil }
            if q.area < 0.18 { hint = .closer; since = nil } else if !automatic { hint = .manual } else if shot != nil { hint = .next; since = nil }
            else {
                hint = .hold
                if moved > 0.022 || device?.isAdjustingFocus == true { since = nil } else if since == nil { since = Date() }
                if let s = since { part = min(1, Date().timeIntervalSince(s) / 0.9); fire = part >= 1 && Date().timeIntervalSince(shotAt) > 1.5 }
            }
        } else { lost += 1; since = nil; if lost > 4 { last = nil; shot = nil } }
        let show = last
        Task { @MainActor in showing(show, size); if self.hint != hint { self.hint = hint }; steady = part }
        if fire { since = nil; shoot() }
    }
}

struct ScanPreview: UIViewRepresentable {
    let camera: ScanCamera
    func makeUIView(context: Context) -> Box { Box(camera) }
    func updateUIView(_: Box, context: Context) {}
    final class Box: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        private var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        private let shape = CAShapeLayer(), camera: ScanCamera
        private var turn: AVCaptureDevice.RotationCoordinator?, watch: NSKeyValueObservation?
        init(_ c: ScanCamera) {
            camera = c; super.init(frame: .zero); backgroundColor = .black
            preview.session = c.session; preview.videoGravity = .resizeAspectFill
            shape.lineWidth = 3; shape.lineJoin = .round; shape.strokeColor = UIColor(red: 0.45, green: 0.55, blue: 1, alpha: 1).cgColor; shape.fillColor = UIColor(red: 0.45, green: 0.55, blue: 1, alpha: 0.22).cgColor; layer.addSublayer(shape)
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap))); c.showing = { [weak self] q, s in self?.show(q, s) }
        }
        required init?(coder: NSCoder) { nil }
        override func layoutSubviews() {
            super.layoutSubviews(); shape.frame = bounds
            guard turn == nil, let d = (camera.session.inputs.first as? AVCaptureDeviceInput)?.device else { return }
            let t = AVCaptureDevice.RotationCoordinator(device: d, previewLayer: preview); turn = t
            watch = t.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] t, _ in let a = t.videoRotationAngleForHorizonLevelPreview; DispatchQueue.main.async { guard let self else { return }; if let c = self.preview.connection, c.isVideoRotationAngleSupported(a) { c.videoRotationAngle = a }; self.camera.rotate(a) } }
        }
        @objc private func tap(_ g: UITapGestureRecognizer) { camera.focus(preview.captureDevicePointConverted(fromLayerPoint: g.location(in: self))) }
        private func show(_ q: ScanQuad?, _ s: CGSize) {
            if turn == nil { setNeedsLayout() }
            guard let q, s.width > 0 else { shape.path = nil; return }
            // Mesma conta do "preencher" da prévia.
            let k = max(bounds.width / s.width, bounds.height / s.height), ox = (bounds.width - s.width * k) / 2, oy = (bounds.height - s.height * k) / 2, p = UIBezierPath()
            for (i, c) in q.points.enumerated() { let a = CGPoint(x: ox + c.x * s.width * k, y: oy + c.y * s.height * k); if i == 0 { p.move(to: a) } else { p.addLine(to: a) } }
            p.close(); let old = shape.path; shape.path = p.cgPath
            if let old { let a = CABasicAnimation(keyPath: "path"); a.fromValue = old; a.toValue = p.cgPath; a.duration = 0.1; shape.add(a, forKey: "p") }
        }
    }
}
