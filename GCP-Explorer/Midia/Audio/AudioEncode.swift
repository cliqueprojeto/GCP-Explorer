import AVFoundation
import Foundation

struct AudioQuality: Identifiable, Hashable { let value: Int; let label: String; var id: Int { value } }

/// Formatos de saída do estúdio e do conversor.
enum AudioFileFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case mp3, m4a, aac, flac, alac, wav, aiff, caf, opus
    var id: Self { self }
    var ext: String { self == .alac ? "m4a" : rawValue }
    var label: String {
        switch self {
        case .mp3: "MP3"
        case .m4a: "AAC (M4A)"
        case .aac: "AAC (ADTS)"
        case .flac: "FLAC"
        case .alac: "ALAC (Apple Lossless)"
        case .wav: "WAV"
        case .aiff: "AIFF"
        case .caf: "CAF"
        case .opus: "Opus"
        }
    }
    var lossless: Bool { [.flac, .alac, .wav, .aiff, .caf].contains(self) }
    /// kbps nos formatos com perda; bits nos demais.
    var qualities: [AudioQuality] {
        func k(_ v: [Int]) -> [AudioQuality] { v.map { AudioQuality(value: $0, label: "\($0) kbps") } }
        switch self {
        case .mp3: return k([320, 256, 192, 128])
        case .m4a, .aac: return k([256, 192, 128, 96, 64])
        case .opus: return k([128, 96]) + [AudioQuality(value: 48, label: "48 kbps (voz)"), AudioQuality(value: 24, label: "24 kbps (WhatsApp)")]
        case .wav, .caf: return [AudioQuality(value: 24, label: "24 bits"), AudioQuality(value: 16, label: "16 bits"), AudioQuality(value: 32, label: "32 bits float")]
        case .aiff, .flac, .alac: return [AudioQuality(value: 24, label: "24 bits"), AudioQuality(value: 16, label: "16 bits")]
        }
    }
    static func matching(_ url: URL) -> AudioFileFormat {
        switch url.pathExtension.lowercased() {
        case "wav": .wav
        case "aif", "aiff": .aiff
        case "caf": .caf
        case "flac": .flac
        case "mp3": .mp3
        case "aac": .aac
        case "opus", "ogg", "oga": .opus
        default: .m4a
        }
    }
    /// Aceita nomes usados pelo assistente ("wav24", "mp3", "apple lossless"…).
    static func named(_ name: String) -> AudioFileFormat? {
        let n = name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if let f = AudioFileFormat(rawValue: n) { return f }
        switch n {
        case "wav24", "wave": return .wav
        case "aif": return .aiff
        case "ogg", "oga", "opusvoice", "whatsapp": return .opus
        case "mp3v0": return .mp3
        case "apple lossless": return .alac
        default: return nil
        }
    }
    func estimatedBytes(seconds: Double, rate: Double, channels: Int, quality: Int) -> Int {
        let q = Double(quality)
        switch self {
        case .mp3, .m4a, .aac, .opus: return Int(seconds * q * 125)
        case .wav, .aiff, .caf: return Int(seconds * rate * Double(channels) * q / 8)
        case .flac, .alac: return Int(seconds * rate * Double(channels) * q / 8 * 0.6)
        }
    }
}

struct AudioEncodeOptions: Codable, Equatable, Sendable {
    var kbps: Int?
    var bits: Int?
    var sampleRate: Double?
    var mono = false
    var normalize = false
    var denoise = false
    var highpass = false
    var keepTags = true
    init(kbps: Int? = nil, bits: Int? = nil, sampleRate: Double? = nil, mono: Bool = false) { self.kbps = kbps; self.bits = bits; self.sampleRate = sampleRate; self.mono = mono }
    init(quality: Int, for f: AudioFileFormat) { if f.lossless { bits = quality } else { kbps = quality } }
}

enum AudioEncode {
    typealias Progress = @Sendable (Double) -> Void

    /// Grava `reader` em `url` no formato pedido. Em falha ou cancelamento não deixa arquivo parcial.
    static func write(_ reader: AudioBlockReader, to url: URL, format: AudioFileFormat, options o: AudioEncodeOptions = .init(), tags: AudioTags = .init(), progress: Progress? = nil) async throws {
        var src = reader
        if o.mono, src.channelCount > 1 { src = AudioMixReader(src, channels: 1) }
        src = try AudioResampleReader.ifNeeded(src, o.sampleRate)
        do {
            switch format {
            case .mp3: try AudioMP3Encoder.write(src, to: url, kbps: o.kbps ?? 320, tags: tags, progress: progress)
            case .opus: try AudioOpusEncoder.write(src, to: url, kbps: o.kbps ?? 128, voice: o.mono, tags: tags, progress: progress)
            default:
                try system(src, to: url, format: format, options: o, progress: progress)
                if format == .flac { try tags.embedFLAC(url) }
                if format == .m4a || format == .alac { try await tags.embedM4A(url) }
            }
        } catch { try? FileManager.default.removeItem(at: url); throw error }
    }

    /// Formatos gravados pelo próprio sistema (AVAudioFile).
    static func system(_ reader: AudioBlockReader, to url: URL, format: AudioFileFormat, options o: AudioEncodeOptions, progress: ((Double) -> Void)?) throws {
        var src = reader
        var settings: [String: Any] = [AVNumberOfChannelsKey: src.channelCount]
        let bits = o.bits ?? 24
        switch format {
        case .wav, .caf:
            settings[AVFormatIDKey] = kAudioFormatLinearPCM
            settings[AVLinearPCMBitDepthKey] = bits; settings[AVLinearPCMIsFloatKey] = bits == 32
            settings[AVLinearPCMIsBigEndianKey] = false; settings[AVLinearPCMIsNonInterleaved] = false
        case .aiff:
            settings[AVFormatIDKey] = kAudioFormatLinearPCM
            settings[AVLinearPCMBitDepthKey] = min(24, bits); settings[AVLinearPCMIsFloatKey] = false
            settings[AVLinearPCMIsBigEndianKey] = true; settings[AVLinearPCMIsNonInterleaved] = false
        case .flac, .alac:
            settings[AVFormatIDKey] = format == .flac ? kAudioFormatFLAC : kAudioFormatAppleLossless
            settings[AVEncoderBitDepthHintKey] = min(24, bits)
        case .m4a, .aac:
            // AAC-LC: até 48 kHz e com teto de bits por taxa de amostragem.
            if src.sampleRate > 48000 { src = try AudioResampleReader(src, sampleRate: 48000) }
            else if ![8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000].contains(src.sampleRate) { src = try AudioResampleReader(src, sampleRate: 48000) }
            settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
            settings[AVEncoderBitRateKey] = aacRate(o.kbps ?? 256, src.sampleRate, src.channelCount)
        default: throw AudioStudioError.format(format.label)
        }
        settings[AVSampleRateKey] = src.sampleRate
        guard let pcm = AVAudioFormat(standardFormatWithSampleRate: src.sampleRate, channels: AVAudioChannelCount(src.channelCount)) else { throw AudioStudioError.encode(format.label) }
        let dither = (format.lossless && bits == 16)
        var seed: UInt64 = 0x9e37_79b9_7f4a_7c15, done = 0
        func noise() -> Float { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return Float(seed >> 40) / Float(1 << 24) }
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            while var b = try src.next() {
                try Task.checkCancellation()
                if dither { for c in b.indices { for i in b[c].indices { b[c][i] = max(-1, min(1, b[c][i] + (noise() - noise()) / 32768)) } } }
                guard let buf = AVAudioPCMBuffer.from(b, format: pcm) else { throw AudioStudioError.encode(format.label) }
                try file.write(from: buf)
                done += b[0].count
                if src.totalFrames > 0 { progress?(min(1, Double(done) / Double(src.totalFrames))) }
            }
        }
        guard done > 0 else { throw AudioStudioError.empty }
    }
    /// Maior taxa aceita pelo codificador que não passe da pedida.
    private static func aacRate(_ kbps: Int, _ rate: Double, _ ch: Int) -> Int {
        var d = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 1024, mBytesPerFrame: 0, mChannelsPerFrame: UInt32(ch), mBitsPerChannel: 0, mReserved: 0)
        guard let pcm = AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(ch)), let aac = AVAudioFormat(streamDescription: &d),
              let list = AVAudioConverter(from: pcm, to: aac)?.applicableEncodeBitRates?.map(\.intValue), let low = list.min() else { return 64000 * ch }
        return list.filter { $0 <= kbps * 1000 }.max() ?? low
    }

    /// Converte um arquivo inteiro (áudio ou trilha de vídeo).
    static func convert(_ url: URL, to out: URL, format: AudioFileFormat, options o: AudioEncodeOptions, progress: Progress? = nil) async throws {
        try await audioDetached {
            var measured: [AudioProcessor] = []
            // Efeitos que precisam medir antes trabalham sobre uma cópia decodificada.
            if o.denoise || o.normalize {
                let raw = try AudioPaths.temp("conv.gcpraw")
                defer { AudioPaths.discard(raw) }
                try await AudioDecode.raw(url, to: raw) { progress?($0 * 0.3) }
                let file = try AudioRawFile(raw)
                func base() -> AudioBlockReader { o.mono && file.channelCount > 1 ? AudioMixReader(file.reader(), channels: 1) : file.reader() }
                if o.highpass { measured.append(FXBiquad(.highpass, 80, rate: file.sampleRate)) }
                if o.denoise { measured.append(FXDenoise(profile: try .measure(base()), amount: 0.8)) }
                if o.normalize {
                    let pre = try AudioPaths.temp("norm.gcpraw")
                    defer { AudioPaths.discard(pre) }
                    let source: AudioRawFile
                    if measured.isEmpty, !o.mono { source = file } else { try AudioRawWriter.write(AudioChainReader(base(), measured), to: pre); source = try AudioRawFile(pre) }
                    let fix = AudioLoudness.correction(try AudioLoudness.measure(source.reader()), rate: source.sampleRate)
                    try await write(AudioChainReader(source.reader(), fix), to: out, format: format, options: o, tags: o.keepTags ? await .read(url) : .init()) { progress?(0.4 + $0 * 0.6) }
                } else {
                    try await write(AudioChainReader(base(), measured), to: out, format: format, options: o, tags: o.keepTags ? await .read(url) : .init()) { progress?(0.4 + $0 * 0.6) }
                }
                return
            }
            var r = try await AudioDecode.open(url)
            if o.highpass { r = AudioChainReader(r, [FXBiquad(.highpass, 80, rate: r.sampleRate)]) }
            try await write(r, to: out, format: format, options: o, tags: o.keepTags ? await .read(url) : .init(), progress: progress)
        }
    }
}
