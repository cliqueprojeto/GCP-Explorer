import AVFoundation
import Foundation

/// Abre qualquer áudio (ou a trilha de um vídeo) que o app aceita.
enum AudioDecode {
    typealias Progress = @Sendable (Double) -> Void

    /// Leitor em blocos, no máximo estéreo.
    static func open(_ url: URL) async throws -> AudioBlockReader {
        if url.pathExtension == "gcpraw" { return try AudioRawFile(url).reader() }
        guard FileManager.default.isReadableFile(atPath: url.path) else { throw AudioStudioError.decode(url.lastPathComponent) }
        let head = try FileHandle(forReadingFrom: url)
        let first = (try? head.read(upToCount: 64)) ?? Data()
        try? head.close()
        if first.prefix(4) == Data("OggS".utf8) {
            if first.range(of: Data("OpusHead".utf8)) != nil { return try AudioOggOpusReader(url) }
            if first.range(of: Data("\u{1}vorbis".utf8)) != nil { return try AudioVorbisReader(url) }
            throw AudioStudioError.format("Ogg")
        }
        if first.prefix(4) == Data([0x1a, 0x45, 0xdf, 0xa3]) { return try AudioMatroskaOpusReader(url) }
        if let f = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false), f.length > 0, f.processingFormat.channelCount <= 2 {
            return AudioFileReader(f)
        }
        return try await AudioAssetReader.open(url)
    }

    /// Decodifica para o formato bruto do estúdio.
    static func raw(_ url: URL, to target: URL, progress: Progress? = nil) async throws {
        let r = try await open(url)
        guard try AudioRawWriter.write(r, to: target, progress: progress) > 0 else {
            try? FileManager.default.removeItem(at: target)
            throw AudioStudioError.noAudio(url.lastPathComponent)
        }
    }

    /// Arquivo que AVAudioFile/AVPlayer abrem: o próprio, quando possível, ou um CAF decodificado
    /// (guardado em Caches e reaproveitado enquanto o original não mudar).
    static func pcmFile(for url: URL) async throws -> URL {
        if let f = try? AVAudioFile(forReading: url), f.length > 0 { return url }
        return try await audioDetached {
            let info = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let stamp = "\(url.path)|\(info.fileSize ?? 0)|\(info.contentModificationDate?.timeIntervalSince1970 ?? 0)"
            var h: UInt64 = 0xcbf2_9ce4_8422_2325
            for b in stamp.utf8 { h = (h ^ UInt64(b)) &* 0x100_0000_01b3 }
            let dir = URL.cachesDirectory.appendingPathComponent("AudioPCM", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let out = dir.appendingPathComponent(String(h, radix: 16) + ".caf")
            if let f = try? AVAudioFile(forReading: out), f.length > 0 { return out }
            let part = dir.appendingPathComponent(UUID().uuidString + ".caf")
            defer { try? FileManager.default.removeItem(at: part) }
            try AudioEncode.system(try await open(url), to: part, format: .caf, options: AudioEncodeOptions(bits: 16), progress: nil)
            try? FileManager.default.removeItem(at: out)
            try FileManager.default.moveItem(at: part, to: out)
            return out
        }
    }

    static func duration(_ url: URL) async -> Double {
        if let r = try? await open(url), r.totalFrames > 0 { return Double(r.totalFrames) / r.sampleRate }
        let d = try? await AVURLAsset(url: url).load(.duration).seconds
        return d.map { $0.isFinite ? $0 : 0 } ?? 0
    }
}

final class AudioFileReader: AudioBlockReader {
    private let file: AVAudioFile
    init(_ f: AVAudioFile) { file = f }
    var sampleRate: Double { file.processingFormat.sampleRate }
    var channelCount: Int { Int(file.processingFormat.channelCount) }
    var totalFrames: Int { Int(file.length) }
    func next() throws -> [[Float]]? {
        guard file.framePosition < file.length, let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16384) else { return nil }
        do { try file.read(into: b) } catch { if file.framePosition > 0 { return nil }; throw error }
        return b.frameLength > 0 ? b.blocks : nil
    }
}

/// Trilha de vídeos, áudio multicanal e contêineres que AVAudioFile não abre.
final class AudioAssetReader: AudioBlockReader {
    private let reader: AVAssetReader, output: AVAssetReaderOutput
    let sampleRate: Double, channelCount: Int, totalFrames: Int
    private init(_ r: AVAssetReader, _ o: AVAssetReaderOutput, rate: Double, channels: Int, frames: Int) { reader = r; output = o; sampleRate = rate; channelCount = channels; totalFrames = frames }
    deinit { reader.cancelReading() }

    static func open(_ url: URL) async throws -> AudioAssetReader {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let tracks: [AVAssetTrack]
        do { tracks = try await asset.loadTracks(withMediaType: .audio) } catch { throw AudioStudioError.decode(url.lastPathComponent) }
        guard let track = tracks.first else { throw AudioStudioError.noAudio(url.lastPathComponent) }
        return try await open(asset, track)
    }
    static func open(_ asset: AVAsset, _ track: AVAssetTrack) async throws -> AudioAssetReader {
        let desc = try await track.load(.formatDescriptions).first
        let base = desc.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
        let ch = min(2, max(1, Int(base?.mChannelsPerFrame ?? 2)))
        let rate = Double(base?.mSampleRate ?? 48000)
        let sr = rate >= 8000 && rate <= 192_000 ? rate : 48000
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false, AVNumberOfChannelsKey: ch, AVSampleRateKey: sr]
        let out = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: settings)
        out.alwaysCopiesSampleData = false
        guard reader.canAdd(out) else { throw AudioStudioError.format("PCM") }
        reader.add(out)
        guard reader.startReading() else { throw reader.error ?? AudioStudioError.format("PCM") }
        let dur = try await track.load(.timeRange).duration.seconds
        return AudioAssetReader(reader, out, rate: sr, channels: ch, frames: dur.isFinite ? Int(dur * sr) : 0)
    }
    func next() throws -> [[Float]]? {
        while let s = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(s) else { continue }
            let bytes = CMBlockBufferGetDataLength(block), n = bytes / 4 / channelCount
            guard n > 0 else { continue }
            var inter = [Float](repeating: 0, count: n * channelCount)
            guard inter.withUnsafeMutableBytes({ CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n * channelCount * 4, destination: $0.baseAddress!) }) == noErr else { continue }
            if channelCount == 1 { return [inter] }
            return (0..<channelCount).map { c in (0..<n).map { inter[$0 * channelCount + c] } }
        }
        if reader.status == .failed { throw reader.error ?? AudioStudioError.format("PCM") }
        return nil
    }
}
