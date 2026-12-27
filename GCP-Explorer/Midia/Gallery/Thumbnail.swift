import AVFoundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Miniaturas com cache em memória e em disco (Caches/thumbs).
enum ThumbStore {
    private static let memory: NSCache<NSString, CGImage> = { let c = NSCache<NSString, CGImage>(); c.totalCostLimit = 160 << 20; return c }()
    private static let folder: URL = {
        let u = URL.cachesDirectory.appendingPathComponent("thumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    private static let gate = Gate(4)

    static func cached(_ id: UUID) -> CGImage? { memory.object(forKey: id.uuidString as NSString) }

    static func load(_ item: MediaItem, url: URL) async -> CGImage? {
        if let m = cached(item.id) { return m }
        await gate.enter()
        defer { Task { await gate.leave() } }
        if Task.isCancelled { return nil }
        let disk = folder.appendingPathComponent(item.id.uuidString + ".heic")
        if let src = CGImageSourceCreateWithURL(disk as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) {
            store(img, item.id); return img
        }
        guard let img = await make(url, kind: item.kind, max: 480) else { return nil }
        store(img, item.id)
        if let out = CGImageDestinationCreateWithURL(disk as CFURL, UTType.heic.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(out, img, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
            CGImageDestinationFinalize(out)
        }
        return img
    }
    private static func store(_ i: CGImage, _ id: UUID) { memory.setObject(i, forKey: id.uuidString as NSString, cost: i.bytesPerRow * i.height) }

    static func make(_ url: URL, kind: MediaKind, max: CGFloat) async -> CGImage? {
        switch kind {
        case .photo: return image(url, max: max)
        case .video:
            let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            g.appliesPreferredTrackTransform = true
            g.maximumSize = CGSize(width: max, height: max)
            if let i = try? await g.image(at: CMTime(seconds: 1, preferredTimescale: 600)).image { return i }
            return try? await g.image(at: .zero).image
        case .audio:
            let asset = AVURLAsset(url: url)
            guard let entries = try? await asset.load(.commonMetadata),
                  let art = AVMetadataItem.metadataItems(from: entries, filteredByIdentifier: .commonIdentifierArtwork).first,
                  let data = try? await art.load(.dataValue), let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(src, 0, options(max))
        }
    }
    static func image(_ url: URL, max: CGFloat) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, options(max))
    }
    private static func options(_ max: CGFloat) -> CFDictionary {
        [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
         kCGImageSourceThumbnailMaxPixelSize: max, kCGImageSourceShouldCacheImmediately: true] as CFDictionary
    }
    static func clear() { memory.removeAllObjects(); try? FileManager.default.removeItem(at: folder); try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
}

/// Limita decodificações simultâneas.
actor Gate {
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []
    init(_ n: Int) { free = n }
    func enter() async { if free > 0 { free -= 1 } else { await withCheckedContinuation { waiting.append($0) } } }
    func leave() { if waiting.isEmpty { free += 1 } else { waiting.removeLast().resume() } }
}

struct MediaThumbnail: View {
    let item: MediaItem
    let url: URL
    var fit = false
    @State private var image: CGImage?
    @State private var missing = false
    @Environment(\.palette) private var p

    var body: some View {
        Rectangle().fill(p.surface)
            .overlay {
                if let image = image ?? ThumbStore.cached(item.id) {
                    Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: fit ? .fit : .fill)
                } else {
                    Image(systemName: missing && item.kind != .audio ? "exclamationmark.triangle" : item.kind.icon).font(.title2).foregroundStyle(p.dim)
                }
            }
            .clipped()
            .task(id: item.id) {
                image = await ThumbStore.load(item, url: url)
                missing = image == nil && !Task.isCancelled
            }
            .accessibilityHidden(true)
    }
}
