import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox

/// Formatos de saída do conversor. `rawValue` é o nome aceito pelo assistente ("mp4", "mp3", "jpg"…).
enum MediaConvertFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case mp4, hevc, mov, m4v, prores, threegp = "3gp", remux
    case mp3, m4a, aac, flac, alac, wav, aiff, caf, opus
    case jpg, png, heic, tiff, bmp, gif, pdf, ico, webp, avif, apng
    var id: Self { self }
    static let videos: [Self] = [Self.mp4, .hevc, .mov, .prores, .m4v, .threegp, .remux].filter(\.available)
    static let audios: [Self] = [.mp3, .m4a, .aac, .flac, .alac, .wav, .aiff, .caf, .opus]
    static let images: [Self] = [Self.jpg, .png, .heic, .webp, .avif, .tiff, .bmp, .gif, .ico, .pdf].filter(\.available)
    static let animations: [Self] = [.gif, .apng]

    var label: String {
        switch self {
        case .mp4: "MP4 · H.264"; case .hevc: "MP4 · H.265/HEVC"; case .mov: "MOV · H.264"; case .m4v: "M4V · H.264"; case .prores: "MOV · ProRes 422"; case .threegp: "3GP"
        case .remux: "MP4 (troca rápida sem recodificar)"
        case .jpg: "JPEG (.jpg)"; case .png: "PNG"; case .heic: "HEIC"; case .tiff: "TIFF"; case .bmp: "BMP"; case .gif: "GIF"; case .pdf: "PDF"; case .ico: "ICO"; case .webp: "WebP"; case .avif: "AVIF"; case .apng: "APNG"
        default: audio?.label ?? rawValue
        }
    }
    var ext: String {
        switch self {
        case .hevc, .remux: "mp4"; case .prores: "mov"; case .apng: "png"
        default: audio?.ext ?? rawValue
        }
    }
    var audio: AudioFileFormat? { AudioFileFormat(rawValue: rawValue) }
    var isVideo: Bool { [.mp4, .hevc, .mov, .prores, .m4v, .threegp, .remux].contains(self) }
    fileprivate var type: CFString? {
        switch self {
        case .jpg: UTType.jpeg.identifier as CFString; case .png, .apng: UTType.png.identifier as CFString; case .heic: UTType.heic.identifier as CFString; case .tiff: UTType.tiff.identifier as CFString
        case .bmp: UTType.bmp.identifier as CFString; case .gif: UTType.gif.identifier as CFString; case .ico: UTType.ico.identifier as CFString
        case .webp: "org.webmproject.webp" as CFString; case .avif: "public.avif" as CFString
        default: nil
        }
    }
    /// Só aparece o que o sistema sabe gravar.
    var available: Bool {
        if self == .prores { return Self.canProRes }
        guard let type else { return true }
        return Self.writable.contains(type as String)
    }
    /// Só alguns iPads/iPhones (chips M e Pro) codificam ProRes.
    private static let canProRes: Bool = {
        var list: CFArray?
        VTCopyVideoEncoderList(nil, &list)
        return ((list as? [[CFString: Any]]) ?? []).contains { ($0[kVTVideoEncoderList_CodecType] as? NSNumber)?.uint32Value == kCMVideoCodecType_AppleProRes422 }
    }()
    private static let writable: Set<String> = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
    fileprivate var container: AVFileType {
        switch self { case .mov, .prores: .mov; case .m4v: .m4v; case .threegp: .mobile3GPP; default: .mp4 }
    }
}

struct MediaConvertOptions: Codable, Equatable, Sendable {
    enum Quality: String, Codable, CaseIterable, Sendable { case high, balanced, small }
    // Vídeo
    var quality = Quality.balanced
    /// 0 = original; 1920 = 1080×1920 (vertical); os demais limitam o lado menor.
    var height = 0
    var fps = 0.0
    var speed = 1.0
    var mute = false
    var audioKbps = 0
    var maxKbps = 0
    // Animação e quadro
    var start = 0.0
    var length = 15.0
    /// Instante do quadro (nil = 10% da duração).
    var frameAt: Double?
    // Imagem
    var imageQuality = 88
    var maxSide = 0
    var metadata = true
    // Áudio (`audio.normalize` também vale para vídeo)
    var audio = AudioEncodeOptions()
}

struct MediaConvertInfo: Sendable {
    var codec = "", width = 0, height = 0, fps = 0.0, duration = 0.0, bitrate = 0.0, bytes = 0, hasAudio = false, hdr = false
    static func probe(_ url: URL) async -> MediaConvertInfo {
        var i = MediaConvertInfo()
        i.bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        let a = AVURLAsset(url: url)
        i.duration = (try? await a.load(.duration).seconds).flatMap { $0.isFinite ? $0 : nil } ?? 0
        if let t = try? await a.loadTracks(withMediaType: .video).first, let (size, tr, rate, bits, desc) = try? await t.load(.naturalSize, .preferredTransform, .nominalFrameRate, .estimatedDataRate, .formatDescriptions) {
            let r = CGRect(origin: .zero, size: size).applying(tr)
            i.width = Int(abs(r.width).rounded()); i.height = Int(abs(r.height).rounded()); i.fps = Double(rate); i.bitrate = Double(bits)
            if let d = desc.first {
                let c = CMFormatDescriptionGetMediaSubType(d)
                i.codec = String(bytes: [UInt8(c >> 24 & 255), UInt8(c >> 16 & 255), UInt8(c >> 8 & 255), UInt8(c & 255)], encoding: .ascii) ?? ""
                let tf = CMFormatDescriptionGetExtension(d, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
                i.hdr = tf == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String) || tf == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
            }
        }
        i.hasAudio = ((try? await a.loadTracks(withMediaType: .audio)) ?? []).isEmpty == false
        return i
    }
}

enum MediaConverter {
    typealias Progress = @Sendable (Double) -> Void

    /// Converte um arquivo e devolve o resultado em pasta temporária (nome do original, extensão nova).
    static func convert(_ url: URL, to format: MediaConvertFormat, options: MediaConvertOptions = .init(), name: String? = nil, progress: Progress? = nil) async throws -> URL {
        let out = try AudioPaths.temp(AudioPaths.safe(name ?? AudioPaths.stem(url.lastPathComponent)) + "." + format.ext)
        do {
            try await audioDetached {
                guard let kind = MediaKind.identify(url) else { throw AudioStudioError.format(url.pathExtension) }
                switch (kind, format) {
                case (.photo, _) where MediaConvertFormat.images.contains(format) || format == .apng: try image(url, out, format, options)
                case (.video, .gif), (.video, .apng): try await animation(url, out, format, options, progress)
                case (.video, _) where format.isVideo: try await video(url, out, format, options, progress)
                case (.video, _) where MediaConvertFormat.images.contains(format): try await frame(url, out, format, options)
                case (.video, _), (.audio, _):
                    guard let a = format.audio else { throw AudioStudioError.message(L("Não dá para converter {0} em {1}.", url.pathExtension.uppercased(), format.label)) }
                    try await AudioEncode.convert(url, to: out, format: a, options: options.audio, progress: progress)
                default: throw AudioStudioError.message(L("Não dá para converter {0} em {1}.", url.pathExtension.uppercased(), format.label))
                }
            }
            return out
        } catch { AudioPaths.discard(out); throw error }
    }
    @MainActor
    static func convert(item: MediaItem, library: MediaLibrary = .shared, to format: MediaConvertFormat, options: MediaConvertOptions = .init(), progress: Progress? = nil) async throws -> URL {
        try await convert(library.file(for: item), to: format, options: options, name: AudioPaths.stem(item.originalName), progress: progress)
    }

    // MARK: Vídeo

    static func size(_ w: Int, _ h: Int, limit: Int) -> (Int, Int) {
        var k = 1.0
        if limit == 1920 { k = min(1, 1920 / Double(max(w, h, 1)), 1080 / Double(max(1, min(w, h)))) } else if limit > 0 { k = min(1, Double(limit) / Double(max(1, min(w, h)))) }
        func even(_ v: Double) -> Int { max(16, Int((v / 2).rounded()) * 2) }
        return (even(Double(w) * k), even(Double(h) * k))
    }
    /// Bits por segundo: bits por pixel conforme a qualidade, sem passar muito do original.
    static func bitrate(_ i: MediaConvertInfo, _ f: MediaConvertFormat, _ o: MediaConvertOptions) -> Int {
        let (w, h) = size(i.width, i.height, limit: o.height), fps = o.fps > 0 ? min(o.fps, max(1, i.fps * o.speed)) : max(1, i.fps)
        if f == .prores { return Int(Double(w * h) * fps * 2.4) }
        let bpp = o.quality == .high ? 0.15 : o.quality == .balanced ? 0.09 : 0.05
        var b = Double(w * h) * fps * bpp * (f == .hevc ? 0.6 : 1)
        if i.bitrate > 0, i.width > 0 {
            let area = Double(w * h) / Double(i.width * i.height), newer = ["hvc1", "hev1", "av01", "vp09"].contains(i.codec)
            b = min(b, i.bitrate * max(area, 0.25) * o.speed * (newer && f != .hevc ? 1.7 : 1.1))
        }
        if o.maxKbps > 0 { b = min(b, Double(o.maxKbps) * 1000) }
        return max(200_000, Int(b))
    }
    static func estimatedBytes(_ i: MediaConvertInfo, _ f: MediaConvertFormat, _ o: MediaConvertOptions) -> Int {
        if f == .remux { return i.bytes }
        if let a = f.audio { return a.estimatedBytes(seconds: i.duration, rate: o.audio.sampleRate ?? 48000, channels: o.audio.mono ? 1 : 2, quality: o.audio.kbps ?? o.audio.bits ?? (a.lossless ? 24 : 192)) }
        guard f.isVideo, i.width > 0 else { return 0 }
        let audio = i.hasAudio && !o.mute ? Double(audioRate(o, f)) * 1000 : 0
        let rate: Double = Double(bitrate(i, f, o)) + (f == .prores ? 1_536_000.0 : audio)
        let seconds: Double = i.duration / max(0.1, o.speed)
        return Int(rate * seconds / 8)
    }
    private static func audioRate(_ o: MediaConvertOptions, _ f: MediaConvertFormat) -> Int { o.audioKbps > 0 ? o.audioKbps : o.quality == .high ? 256 : o.quality == .balanced ? 160 : 96 }

    private static func video(_ url: URL, _ out: URL, _ format: MediaConvertFormat, _ o: MediaConvertOptions, _ progress: Progress?) async throws {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let tracks = try? await asset.loadTracks(withMediaType: .video), let track = tracks.first else { throw AudioStudioError.message(L("O iOS não consegue ler o vídeo {0}.", url.lastPathComponent)) }
        guard format.available else { throw AudioStudioError.format(format.label) }
        if format == .remux { return try await remux(asset, out, mute: o.mute, progress) }
        let info = await MediaConvertInfo.probe(url)
        let (natural, transform, range) = try await track.load(.naturalSize, .preferredTransform, .timeRange)
        let (w, h) = size(info.width, info.height, limit: o.height)
        guard info.width > 0, range.duration.seconds > 0 else { throw AudioStudioError.message(L("O iOS não consegue ler o vídeo {0}.", url.lastPathComponent)) }
        let speed = max(0.1, o.speed), length = CMTimeMultiplyByFloat64(range.duration, multiplier: 1 / speed)
        // Composição: rotação, tamanho, quadros por segundo e velocidade.
        let comp = AVMutableComposition()
        guard let lane = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw AudioStudioError.encode(format.label) }
        try lane.insertTimeRange(range, of: track, at: .zero)
        if speed != 1 { lane.scaleTimeRange(CMTimeRange(start: .zero, duration: range.duration), toDuration: length) }
        let box = CGRect(origin: .zero, size: natural).applying(transform)
        let fit = transform.concatenating(CGAffineTransform(translationX: -box.minX, y: -box.minY)).concatenating(CGAffineTransform(scaleX: CGFloat(w) / abs(box.width), y: CGFloat(h) / abs(box.height)))
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: lane); layer.setTransform(fit, at: .zero)
        let step = AVMutableVideoCompositionInstruction(); step.timeRange = CMTimeRange(start: .zero, duration: length); step.layerInstructions = [layer]
        let vc = AVMutableVideoComposition()
        let fps = o.fps > 0 ? o.fps : min(120, info.fps > 0 ? info.fps : 30)
        vc.renderSize = CGSize(width: w, height: h); vc.instructions = [step]
        let nominal = [23.976: 1001, 29.97: 1001, 59.94: 1001, 119.88: 1001].first { abs($0.key - fps) < 0.02 }
        vc.frameDuration = nominal != nil ? CMTime(value: 1001, timescale: CMTimeScale((fps * 1.001).rounded() * 1000)) : CMTime(value: 1000, timescale: CMTimeScale((fps * 1000).rounded()))
        // Cores padrão (HDR vira SDR) para abrir igual em qualquer aparelho.
        vc.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2; vc.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2; vc.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        let reader = try AVAssetReader(asset: comp)
        let ten = format == .prores
        let frames = AVAssetReaderVideoCompositionOutput(videoTracks: [lane], videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: ten ? kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        frames.videoComposition = vc; frames.alwaysCopiesSampleData = false
        guard reader.canAdd(frames) else { throw AudioStudioError.encode(format.label) }
        reader.add(frames)

        let writer = try AVAssetWriter(outputURL: out, fileType: format.container)
        writer.shouldOptimizeForNetworkUse = true
        var vs: [String: Any] = [AVVideoWidthKey: w, AVVideoHeightKey: h, AVVideoCodecKey: (format == .hevc ? AVVideoCodecType.hevc : ten ? .proRes422 : .h264).rawValue]
        if !ten {
            var c: [String: Any] = [AVVideoAverageBitRateKey: bitrate(info, format, o), AVVideoMaxKeyFrameIntervalDurationKey: 2, AVVideoExpectedSourceFrameRateKey: Int(fps.rounded())]
            if format != .hevc { c[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
            vs[AVVideoCompressionPropertiesKey] = c
            vs[AVVideoColorPropertiesKey] = [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
        }
        let vin = AVAssetWriterInput(mediaType: .video, outputSettings: vs)
        guard writer.canAdd(vin) else { throw AudioStudioError.encode(format.label) }
        writer.add(vin)

        // Som: mesmo motor do estúdio (velocidade sem mudar o tom, volume equalizado).
        var sound: AudioBlockReader?, ain: AVAssetWriterInput?, offset = CMTime.zero
        if !o.mute, let at = try? await asset.loadTracks(withMediaType: .audio).first {
            func open() async throws -> AudioBlockReader {
                let r: AudioBlockReader = try await AudioAssetReader.open(asset, at)
                let s: AudioBlockReader = r.channelCount > 2 ? AudioMixReader(r, channels: 2) : r
                return speed == 1 ? s : try AudioStretchReader(s, rate: speed, semitones: 0)
            }
            var chain: AudioBlockReader = try await AudioResampleReader.ifNeeded(open(), 48000)
            if o.audio.normalize { chain = AudioChainReader(chain, AudioLoudness.correction(try AudioLoudness.measure(try await open()), rate: 48000)) }
            let ch = chain.channelCount
            var layout = AudioChannelLayout(); layout.mChannelLayoutTag = ch == 1 ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_Stereo
            let set: [String: Any] = ten
                ? [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: ch, AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
                : [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: ch, AVEncoderBitRateKey: min(audioRate(o, format) * 1000, 160_000 * ch), AVChannelLayoutKey: Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)]
            let i = AVAssetWriterInput(mediaType: .audio, outputSettings: set)
            if writer.canAdd(i) { writer.add(i); ain = i; sound = chain }
            let first = try await at.load(.timeRange).start.seconds - range.start.seconds
            offset = CMTime(seconds: max(0, first / speed), preferredTimescale: 48000)
        }
        guard reader.startReading() else { throw reader.error ?? AudioStudioError.encode(format.label) }
        guard writer.startWriting() else { throw writer.error ?? AudioStudioError.encode(format.label) }
        writer.startSession(atSourceTime: .zero)
        let total = length.seconds
        var videoDone = false, audioDone = sound == nil, at = 0
        do {
            while !videoDone || !audioDone {
                try Task.checkCancellation()
                var moved = false
                if !videoDone, vin.isReadyForMoreMediaData {
                    moved = true
                    try autoreleasepool {
                        if let b = frames.copyNextSampleBuffer() {
                            guard vin.append(b) else { throw writer.error ?? AudioStudioError.encode(format.label) }
                            progress?(min(0.99, CMSampleBufferGetPresentationTimeStamp(b).seconds / total))
                        } else {
                            if reader.status == .failed { throw reader.error ?? AudioStudioError.encode(format.label) }
                            vin.markAsFinished(); videoDone = true
                        }
                    }
                }
                if !audioDone, let sound, let ain, ain.isReadyForMoreMediaData {
                    moved = true
                    if let block = try sound.next(), Double(at) / 48000 < total + 0.1 {
                        if let b = try sample(block, CMTimeAdd(offset, CMTime(value: CMTimeValue(at), timescale: 48000))) { guard ain.append(b) else { throw writer.error ?? AudioStudioError.encode(format.label) } }
                        at += block[0].count
                    } else { ain.markAsFinished(); audioDone = true }
                }
                if writer.status == .failed { throw writer.error ?? AudioStudioError.encode(format.label) }
                if !moved { try await Task.sleep(for: .milliseconds(2)) }
            }
        } catch { reader.cancelReading(); writer.cancelWriting(); throw error }
        writer.endSession(atSourceTime: length)
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? AudioStudioError.encode(format.label) }
        progress?(1)
    }

    /// Bloco de amostras → CMSampleBuffer PCM float intercalado a 48 kHz.
    private static func sample(_ x: [[Float]], _ time: CMTime) throws -> CMSampleBuffer? {
        let n = x.first?.count ?? 0, c = x.count
        guard n > 0 else { return nil }
        var inter = [Float](repeating: 0, count: n * c)
        for ch in 0..<c { for i in 0..<n { inter[i * c + ch] = x[ch][i] } }
        var d = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: UInt32(4 * c), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * c), mChannelsPerFrame: UInt32(c), mBitsPerChannel: 32, mReserved: 0)
        var f: CMAudioFormatDescription?, block: CMBlockBuffer?, out: CMSampleBuffer?
        let bytes = inter.count * 4
        guard CMAudioFormatDescriptionCreate(allocator: nil, asbd: &d, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &f) == noErr, let f,
              CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr, let block,
              CMBlockBufferReplaceDataBytes(with: inter, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) == noErr,
              CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: f, sampleCount: n, presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &out) == noErr else { throw AudioStudioError.encode("PCM") }
        return out
    }

    private static func remux(_ asset: AVURLAsset, _ out: URL, mute: Bool, _ progress: Progress?) async throws {
        let comp = AVMutableComposition()
        for type in mute ? [AVMediaType.video] : [.video, .audio] {
            for t in try await asset.loadTracks(withMediaType: type) {
                let (r, tr) = try await t.load(.timeRange, .preferredTransform)
                guard let c = comp.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                try c.insertTimeRange(r, of: t, at: r.start)
                if type == .video { c.preferredTransform = tr }
            }
        }
        guard let s = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetPassthrough), s.supportedFileTypes.contains(.mp4) else { throw AudioStudioError.encode("MP4") }
        s.shouldOptimizeForNetworkUse = true
        try await AudioExportSession.run(s, to: out, as: .mp4, progress: progress)
    }

    // MARK: Animação e quadro

    private static func generator(_ url: URL, short: Int) async throws -> (AVAssetImageGenerator, Double, Double) {
        let i = await MediaConvertInfo.probe(url)
        guard i.width > 0 else { throw AudioStudioError.message(L("O iOS não consegue ler o vídeo {0}.", url.lastPathComponent)) }
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        g.appliesPreferredTrackTransform = true
        if short > 0 { let (w, h) = size(i.width, i.height, limit: short); g.maximumSize = CGSize(width: w, height: h) }
        return (g, i.duration, i.fps)
    }
    private static func animation(_ url: URL, _ out: URL, _ format: MediaConvertFormat, _ o: MediaConvertOptions, _ progress: Progress?) async throws {
        let (g, duration, source) = try await generator(url, short: o.height > 0 ? min(720, o.height) : 480)
        let fps = max(1, min(source > 0 ? source : 30, o.fps > 0 ? min(24, o.fps) : 12)), start = min(max(0, o.start), max(0, duration - 0.1)), len = min(15, o.length, duration - start)
        let tol = CMTime(seconds: 0.5 / fps, preferredTimescale: 600)
        g.requestedTimeToleranceBefore = tol; g.requestedTimeToleranceAfter = tol
        let n = max(1, Int(len * fps * 1 + 0.001))
        guard let type = format.type, let d = CGImageDestinationCreateWithURL(out as CFURL, type, n, nil) else { throw AudioStudioError.encode(format.label) }
        // GIF guarda o tempo em centésimos: distribui o resto para manter a duração.
        let gif = format == .gif, speed = max(0.1, o.speed)
        CGImageDestinationSetProperties(d, (gif ? [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] : [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGLoopCount: 0]]) as CFDictionary)
        var spent = 0.0
        for i in 0..<n {
            try Task.checkCancellation()
            let img = try await g.image(at: CMTime(seconds: start + Double(i) / fps, preferredTimescale: 6000)).image
            let until = Double(i + 1) / fps / speed
            let delay = gif ? max(0.02, ((until - spent) * 100).rounded() / 100) : until - spent
            spent += delay
            CGImageDestinationAddImage(d, img, (gif ? [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay, kCGImagePropertyGIFUnclampedDelayTime: delay]] : [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: delay]]) as CFDictionary)
            progress?(Double(i + 1) / Double(n + 1))
        }
        guard CGImageDestinationFinalize(d) else { throw AudioStudioError.encode(format.label) }
    }
    private static func frame(_ url: URL, _ out: URL, _ format: MediaConvertFormat, _ o: MediaConvertOptions) async throws {
        let (g, duration, _) = try await generator(url, short: 0)
        g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
        let img = try await g.image(at: CMTime(seconds: min(o.frameAt ?? duration * 0.1, max(0, duration - 0.05)), preferredTimescale: 6000)).image
        try write([(resize(img, o.maxSide), nil, 0)], out, format, o, properties: [:])
    }

    // MARK: Imagem

    private static func image(_ url: URL, _ out: URL, _ format: MediaConvertFormat, _ o: MediaConvertOptions) throws {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary), CGImageSourceGetCount(src) > 0 else { throw MediaFailure.noImage }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0, h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let raw = MediaKind.rawExt.contains(url.pathExtension.lowercased())
        let cap = format == .ico ? 256 : o.maxSide, side = cap > 0 ? min(cap, max(w, h, 1)) : max(w, h)
        // Animações continuam animadas entre GIF e APNG.
        let animated = [.gif, .apng].contains(format) && !raw ? CGImageSourceGetCount(src) : 1
        var list: [(CGImage, Double?, Int)] = []
        for i in 0..<animated {
            try Task.checkCancellation()
            var img: CGImage?
            if raw, let ci = CIRAWFilter(imageURL: url)?.outputImage {
                let k = side > 0 ? min(1, CGFloat(side) / max(ci.extent.width, ci.extent.height)) : 1
                let s = ci.transformed(by: CGAffineTransform(scaleX: k, y: k))
                img = CIContext().createCGImage(s, from: s.extent.integral, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            }
            if img == nil {
                img = CGImageSourceCreateThumbnailAtIndex(src, i, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: side > 0 ? side : 100_000] as CFDictionary)
            }
            guard let img else { throw MediaFailure.noImage }
            var delay: Double?
            if animated > 1, let p = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any] {
                let g = p[kCGImagePropertyGIFDictionary] as? [CFString: Any], a = p[kCGImagePropertyPNGDictionary] as? [CFString: Any]
                delay = g?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? a?[kCGImagePropertyAPNGUnclampedDelayTime] as? Double ?? a?[kCGImagePropertyAPNGDelayTime] as? Double ?? 0.1
            }
            list.append((img, delay, i))
        }
        var keep: [CFString: Any] = [:]
        if o.metadata {
            for k in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] where props[k] != nil { keep[k] = props[k] }
            if var t = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] { t[kCGImagePropertyTIFFOrientation] = nil; keep[kCGImagePropertyTIFFDictionary] = t }
        }
        try write(list, out, format, o, properties: keep)
    }
    private static func resize(_ i: CGImage, _ side: Int) -> CGImage {
        let k = Double(side) / Double(max(i.width, i.height))
        guard side > 0, k < 1 else { return i }
        return redraw(i, Int(Double(i.width) * k), Int(Double(i.height) * k), opaque: false) ?? i
    }
    private static func redraw(_ i: CGImage, _ w: Int, _ h: Int, opaque: Bool) -> CGImage? {
        let space = i.colorSpace?.model == .rgb ? i.colorSpace ?? CGColorSpaceCreateDeviceRGB() : CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let info = opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue
        guard let c = CGContext(data: nil, width: max(1, w), height: max(1, h), bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info) ?? CGContext(data: nil, width: max(1, w), height: max(1, h), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) else { return nil }
        let r = CGRect(x: 0, y: 0, width: max(1, w), height: max(1, h))
        if opaque { c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); c.fill(r) }
        c.interpolationQuality = .high; c.draw(i, in: r)
        return c.makeImage()
    }
    private static func write(_ list: [(CGImage, Double?, Int)], _ out: URL, _ format: MediaConvertFormat, _ o: MediaConvertOptions, properties: [CFString: Any]) throws {
        guard let first = list.first?.0 else { throw MediaFailure.noImage }
        if format == .pdf {
            var box = CGRect(x: 0, y: 0, width: first.width, height: first.height)
            guard let c = CGContext(out as CFURL, mediaBox: &box, nil) else { throw AudioStudioError.encode("PDF") }
            c.beginPDFPage(nil); c.draw(first, in: box); c.endPDFPage(); c.closePDF()
            return
        }
        guard let type = format.type, let d = CGImageDestinationCreateWithURL(out as CFURL, type, list.count, nil) else { throw AudioStudioError.encode(format.label) }
        if list.count > 1 { CGImageDestinationSetProperties(d, (format == .gif ? [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] : [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGLoopCount: 0]]) as CFDictionary) }
        for (img, delay, _) in list {
            var p = properties
            p[kCGImageDestinationLossyCompressionQuality] = Double(max(1, min(100, o.imageQuality))) / 100
            if let delay { p[format == .gif ? kCGImagePropertyGIFDictionary : kCGImagePropertyPNGDictionary] = format == .gif ? [kCGImagePropertyGIFDelayTime: delay] : [kCGImagePropertyAPNGDelayTime: delay] }
            var i = img
            let alpha = ![.none, .noneSkipFirst, .noneSkipLast].contains(img.alphaInfo)
            if [.jpg, .bmp].contains(format) && alpha { i = redraw(img, img.width, img.height, opaque: true) ?? img } // fundo branco
            if format == .ico, img.width != img.height || ![16, 32, 48, 128, 256].contains(img.width) { i = icon(img) ?? img }
            CGImageDestinationAddImage(d, i, p as CFDictionary)
        }
        guard CGImageDestinationFinalize(d) else { throw AudioStudioError.encode(format.label) }
    }
    /// ICO precisa ser quadrado em tamanho padrão.
    private static func icon(_ i: CGImage) -> CGImage? {
        let s = [256, 128, 48, 32, 16].first { $0 <= max(i.width, i.height) } ?? 16, k = Double(s) / Double(max(i.width, i.height))
        guard let c = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let w = Double(i.width) * k, h = Double(i.height) * k
        c.interpolationQuality = .high; c.draw(i, in: CGRect(x: (Double(s) - w) / 2, y: (Double(s) - h) / 2, width: w, height: h))
        return c.makeImage()
    }
}
