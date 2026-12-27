import AVFoundation
import CoreImage
import Foundation

struct NetCue: Equatable { var start: Double; var end: Double; var text: String }

enum NetSubs {
    /// Aceita SRT e WebVTT. `base` é o início do relógio da transmissão (X-TIMESTAMP-MAP).
    static func parse(_ raw: String, base: Double? = nil) -> [NetCue] {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").replacingOccurrences(of: "\u{FEFF}", with: "")
        var shift = 0.0
        if let base, let r = text.range(of: "X-TIMESTAMP-MAP=[^\n]+", options: .regularExpression) {
            let line = String(text[r])
            func field(_ n: String) -> String? { line.range(of: "\(n):[0-9:.]+", options: .regularExpression).map { String(line[$0].dropFirst(n.count + 1)) } }
            let clock = (Double(field("MPEGTS") ?? "") ?? 0) / 90_000
            shift = clock - NetMedia.seconds(field("LOCAL")) - base
            // 900000 é o valor de fábrica dos empacotadores; com mídia começando em zero, não há atraso real.
            if base == 0, clock == 10 { shift = 0 }
        }
        var out: [NetCue] = []
        for block in text.components(separatedBy: "\n\n") {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard let i = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let p = lines[i].replacingOccurrences(of: ",", with: ".").components(separatedBy: "-->")
            guard p.count == 2 else { continue }
            let start = NetMedia.seconds(p[0].trimmingCharacters(in: .whitespaces)) + shift
            let end = NetMedia.seconds(p[1].trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init)) + shift
            let body = lines[(i + 1)...].map { NetHTML.decode($0.replacingOccurrences(of: "<[^>]+>|\\{\\\\[^}]*\\}", with: "", options: .regularExpression)) }.joined(separator: "\n")
            if end > start, end > 0, !body.trimmingCharacters(in: .whitespaces).isEmpty { out.append(NetCue(start: max(0, start), end: end, text: body)) }
        }
        return out
    }
    static func tidy(_ cues: [NetCue]) -> [NetCue] {
        var out: [NetCue] = []
        for c in cues.sorted(by: { $0.start < $1.start }) where out.last != c {
            // A mesma fala repetida no segmento seguinte vira uma só.
            if let l = out.last, l.text == c.text, c.start <= l.end + 0.05 { out[out.count - 1].end = max(l.end, c.end) } else { out.append(c) }
        }
        return out
    }
    static func srt(_ cues: [NetCue]) -> String {
        func f(_ s: Double) -> String { let ms = Int((s * 1000).rounded()); return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000) }
        return cues.enumerated().map { "\($0.offset + 1)\n\(f($0.element.start)) --> \(f($0.element.end))\n\($0.element.text)\n" }.joined(separator: "\n")
    }

    static func fetch(_ sub: NetSubtitle, base: Double?) async throws -> [NetCue] {
        func text(_ d: Data) -> String { String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1) ?? "" }
        let first = try await NetHTTP.data(sub.url, max: 32 << 20)
        guard sub.isPlaylist else { return tidy(parse(text(first))) }
        var cues: [NetCue] = []
        for s in try NetHLS.media(text(first), base: sub.url).segments {
            var d = try await NetHTTP.data(s.url, range: s.range, max: 32 << 20)
            if let k = s.key, let iv = s.iv { d = try NetHLS.decrypt(d, key: try await NetHTTP.data(k), iv: iv) }
            cues += parse(text(d), base: base)
        }
        return tidy(cues)
    }

    /// Faixa de legenda (tx3g) num arquivo próprio, para depois entrar no MP4.
    static func track(_ cues: [NetCue], to url: URL) async throws {
        let ext: [String: Any] = [
            kCMTextFormatDescriptionExtension_DisplayFlags as String: 0,
            kCMTextFormatDescriptionExtension_BackgroundColor as String: [kCMTextFormatDescriptionColor_Red as String: 0, kCMTextFormatDescriptionColor_Green as String: 0, kCMTextFormatDescriptionColor_Blue as String: 0, kCMTextFormatDescriptionColor_Alpha as String: 0],
            kCMTextFormatDescriptionExtension_DefaultTextBox as String: [kCMTextFormatDescriptionRect_Top as String: 0, kCMTextFormatDescriptionRect_Left as String: 0, kCMTextFormatDescriptionRect_Bottom as String: 0, kCMTextFormatDescriptionRect_Right as String: 0],
            kCMTextFormatDescriptionExtension_DefaultStyle as String: [
                kCMTextFormatDescriptionStyle_StartChar as String: 0, kCMTextFormatDescriptionStyle_EndChar as String: 0, kCMTextFormatDescriptionStyle_Font as String: 1, kCMTextFormatDescriptionStyle_FontFace as String: 0, kCMTextFormatDescriptionStyle_FontSize as String: 18,
                kCMTextFormatDescriptionStyle_ForegroundColor as String: [kCMTextFormatDescriptionColor_Red as String: 255, kCMTextFormatDescriptionColor_Green as String: 255, kCMTextFormatDescriptionColor_Blue as String: 255, kCMTextFormatDescriptionColor_Alpha as String: 255]],
            kCMTextFormatDescriptionExtension_HorizontalJustification as String: 1,
            kCMTextFormatDescriptionExtension_VerticalJustification as String: -1,
            kCMTextFormatDescriptionExtension_FontTable as String: ["1": "Sans-Serif"],
        ]
        var format: CMFormatDescription?
        CMFormatDescriptionCreate(allocator: nil, mediaType: kCMMediaType_Subtitle, mediaSubType: kCMSubtitleFormatType_3GText, extensions: ext as CFDictionary, formatDescriptionOut: &format)
        guard let format else { throw NetRemux.failure }
        try? FileManager.default.removeItem(at: url)
        let w = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .subtitle, outputSettings: nil, sourceFormatHint: format)
        guard w.canAdd(input) else { throw NetRemux.failure }
        w.add(input)
        guard w.startWriting() else { throw w.error ?? NetRemux.failure }
        w.startSession(atSourceTime: .zero)
        func put(_ text: String, _ from: Double, _ to: Double) async throws {
            guard to > from else { return }
            let body = Array(text.utf8.prefix(60_000))
            var bytes = withUnsafeBytes(of: UInt16(body.count).bigEndian, Array.init)
            bytes += body
            var block: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes.count, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: bytes.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
            guard let block, CMBlockBufferReplaceDataBytes(with: bytes, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count) == noErr else { throw NetRemux.failure }
            let a = CMTime(seconds: from, preferredTimescale: 1000), b = CMTime(seconds: to, preferredTimescale: 1000)
            var timing = CMSampleTimingInfo(duration: b - a, presentationTimeStamp: a, decodeTimeStamp: .invalid), size = bytes.count, sample: CMSampleBuffer?
            CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
            while !input.isReadyForMoreMediaData, w.status == .writing { try await Task.sleep(for: .milliseconds(5)) }
            guard let sample, input.append(sample) else { throw w.error ?? NetRemux.failure }
        }
        var at = 0.0
        for (i, c) in cues.enumerated() {
            let start = max(at, c.start), end = i + 1 < cues.count ? min(c.end, max(start, cues[i + 1].start)) : c.end
            try await put("", at, start)
            try await put(c.text, start, end)
            at = max(at, end)
        }
        input.markAsFinished()
        await w.finishWriting()
        guard w.status == .completed else { throw w.error ?? NetRemux.failure }
    }
}

struct NetEmbed { var title: String?; var artist: String?; var album: String?; var year: Int?; var artwork: Data?
    var items: [AVMetadataItem] {
        func item(_ id: AVMetadataIdentifier, _ v: (any NSCopying & NSObjectProtocol)?) -> AVMetadataItem? {
            guard let v else { return nil }
            let m = AVMutableMetadataItem()
            m.identifier = id; m.value = v; m.extendedLanguageTag = "und"
            return m
        }
        var all = [item(.commonIdentifierTitle, title as NSString?), item(.commonIdentifierArtist, artist as NSString?), item(.commonIdentifierAlbumName, album as NSString?), item(.iTunesMetadataReleaseDate, year.map { String($0) as NSString })]
        if let artwork {
            let m = AVMutableMetadataItem()
            m.identifier = .commonIdentifierArtwork; m.value = artwork as NSData; m.extendedLanguageTag = "und"
            m.dataType = (artwork.first == 0x89 ? kCMMetadataBaseDataType_PNG : kCMMetadataBaseDataType_JPEG) as String
            all.append(m)
        }
        return all.compactMap { $0 }
    }
}

enum NetRemux {
    static var failure: NetError { .text("O sistema não conseguiu juntar esta transmissão em MP4.") }

    static func asset(_ url: URL) -> AVURLAsset { AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]) }

    /// Junta vídeo, áudio e legendas num MP4/M4A sem recomprimir.
    static func compose(video: [(URL, Double)], audio: [(URL, Double)], subtitles: [(url: URL, language: String)] = [], embed: NetEmbed = NetEmbed(), to out: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        let c = AVMutableComposition()
        var any = false
        let zero = min(video.first?.1 ?? .infinity, audio.first?.1 ?? .infinity)
        var tracks: [AVMediaType: AVMutableCompositionTrack] = [:]
        func add(_ url: URL, _ type: AVMediaType, _ at: Double, language: String? = nil) async throws -> Bool {
            let a = asset(url)
            guard let t = try await a.loadTracks(withMediaType: type).first else { return false }
            let range = try await t.load(.timeRange)
            guard range.duration.seconds > 0, let to = tracks[type] ?? c.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else { return false }
            if type != .subtitle { tracks[type] = to }
            try to.insertTimeRange(range, of: t, at: CMTime(seconds: max(0, at), preferredTimescale: 90_000))
            if type == .video { to.preferredTransform = try await t.load(.preferredTransform) }
            if let language { to.extendedLanguageTag = language }
            return true
        }
        for v in video {
            any = try await add(v.0, .video, v.1 - zero) || any
            if audio.isEmpty { any = try await add(v.0, .audio, v.1 - zero) || any }
        }
        for a in audio { any = try await add(a.0, .audio, a.1 - zero) || any }
        guard any else { throw NetError.text("Nenhuma faixa de áudio ou vídeo compatível nesta transmissão.") }
        for s in subtitles { _ = try await add(s.url, .subtitle, 0, language: s.language) }
        try await export(c, embed: embed, to: out, progress: progress)
    }

    static func export(_ asset: AVAsset, embed: NetEmbed, to out: URL, preset: String = AVAssetExportPresetPassthrough, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        try? FileManager.default.removeItem(at: out)
        guard let s = AVAssetExportSession(asset: asset, presetName: preset) else { throw failure }
        s.outputURL = out
        s.outputFileType = ["m4a": .m4a, "mov": .mov, "m4v": .m4v][out.pathExtension.lowercased()] ?? .mp4
        s.shouldOptimizeForNetworkUse = true
        s.metadata = embed.items
        let watch = Task { while !Task.isCancelled { progress(Double(s.progress)); try? await Task.sleep(for: .milliseconds(300)) } }
        defer { watch.cancel() }
        await withTaskCancellationHandler { await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in s.exportAsynchronously { k.resume() } } } onCancel: { s.cancelExport() }
        try Task.checkCancellation()
        guard s.status == .completed else { throw s.error ?? failure }
    }

    /// Áudio de qualquer arquivo que o sistema abre. `best` mantém a compressão original.
    static func extractAudio(_ source: URL, format: String, embed: NetEmbed, dir: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        let a = asset(source)
        let track: AVAssetTrack
        do {
            guard let t = try await a.loadTracks(withMediaType: .audio).first else { throw NetError.text("Este arquivo não tem áudio.") }
            track = t
        } catch let e as NetError { throw e }
        catch { throw NetError.message(L("O sistema não abre {0} para extrair o áudio. Baixe no modo Vídeo para guardar o arquivo original.", source.pathExtension.uppercased())) }
        if format == "best" || format == "m4a" {
            let out = dir.appendingPathComponent("audio-final.m4a")
            let type = try await track.load(.formatDescriptions).first.map { CMFormatDescriptionGetMediaSubType($0) }
            if let type, [kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2, kAudioFormatAppleLossless].contains(type) {
                let c = AVMutableComposition()
                if let t = c.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                    try t.insertTimeRange(try await track.load(.timeRange), of: track, at: .zero)
                    do { try await export(c, embed: embed, to: out, progress: progress); return out }
                    catch is CancellationError { throw CancellationError() }
                    catch {}   // segue para a conversão
                }
            }
            try await export(a, embed: embed, to: out, preset: AVAssetExportPresetAppleM4A, progress: progress)
            return out
        }
        return try await convert(a, track, format: format, dir: dir, progress: progress)
    }

    private static func convert(_ a: AVAsset, _ track: AVAssetTrack, format: String, dir: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let asbd = try await track.load(.formatDescriptions).first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
        let rate = asbd?.mSampleRate ?? 44_100, channels = Int(asbd?.mChannelsPerFrame ?? 2), total = try await a.load(.duration).seconds
        let source = Int(asbd?.mBitsPerChannel ?? 0), bits = source > 16 ? 24 : 16
        let out = dir.appendingPathComponent("audio-final." + (format == "flac" ? "flac" : "wav"))
        try? FileManager.default.removeItem(at: out)
        let task = Task.detached(priority: .userInitiated) {
            let reader = try AVAssetReader(asset: a)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false])
            guard reader.canAdd(output) else { throw NetRemux.failure }
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? NetRemux.failure }
            var settings: [String: Any] = [AVFormatIDKey: format == "flac" ? kAudioFormatFLAC : kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: bits]
            if format == "flac" { settings[AVEncoderBitDepthHintKey] = bits } else { settings[AVLinearPCMIsFloatKey] = false }
            let file = try AVAudioFile(forWriting: out, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: true)
            while let s = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                let n = CMSampleBufferGetNumSamples(s)
                guard n > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(n)) else { continue }
                buffer.frameLength = AVAudioFrameCount(n)
                guard CMSampleBufferCopyPCMDataIntoAudioBufferList(s, at: 0, frameCount: Int32(n), into: buffer.mutableAudioBufferList) == noErr else { throw NetRemux.failure }
                try file.write(from: buffer)
                progress(CMSampleBufferGetPresentationTimeStamp(s).seconds / max(0.1, total))
            }
            if reader.status == .failed { throw reader.error ?? NetRemux.failure }
        }
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        return out
    }
}
