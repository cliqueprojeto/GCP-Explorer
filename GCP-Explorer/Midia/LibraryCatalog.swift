import AVFoundation
import CryptoKit
import Foundation
import ImageIO

struct CatalogLocation: Codable, Equatable {
    let latitude: Double
    let longitude: Double
}

enum PickFlag: String, Codable { case pick, reject }
enum ColorLabel: String, Codable, CaseIterable, Identifiable {
    case red, yellow, green, blue, purple
    var id: Self { self }
    var hex: UInt32 {
        switch self { case .red: 0xff453a; case .yellow: 0xffd60a; case .green: 0x30d158; case .blue: 0x0a84ff; case .purple: 0xbf5af2 }
    }
    var name: String {
        switch self { case .red: "Vermelho"; case .yellow: "Amarelo"; case .green: "Verde"; case .blue: "Azul"; case .purple: "Roxo" }
    }
}

/// Rosto marcado numa foto; caixa normalizada (0…1, origem no canto superior esquerdo).
struct FaceTag: Codable, Equatable, Identifiable {
    var id = UUID()
    var person: UUID
    var x, y, w, h: Double
    var rect: CGRect { CGRect(x: x, y: y, width: w, height: h) }
}

struct Person: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var tags: [String] = []
    /// Foto e rosto usados como avatar.
    var avatarItem: UUID?
    var avatarFace: UUID?
}

/// Metadados editáveis de música (sobrepõem os embutidos no arquivo).
struct TrackTags: Codable, Equatable {
    var title: String?
    var artist: String?
    var album: String?
    var albumArtist: String?
    var genre: String?
    var year: Int?
    var track: Int?
    var disc: Int?
}

struct MediaDetails: Codable, Equatable {
    var importedAt: Date? = nil
    var recordedAt: Date? = nil
    var location: CatalogLocation? = nil
    var width: Int? = nil
    var height: Int? = nil
    var stars: Int = 0
    var caption: String = ""
    var people: [String] = []
    var albumIDs: Set<UUID> = []
    var flag: PickFlag? = nil
    var label: ColorLabel? = nil
    var faces: [FaceTag] = []
    var tags: TrackTags? = nil
    var duration: Double? = nil
    var size: Int? = nil

    init(importedAt: Date? = nil) { self.importedAt = importedAt }

    // Campos novos são opcionais na leitura: catálogos da 0.2.0 continuam válidos.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        importedAt = try c.decodeIfPresent(Date.self, forKey: .importedAt)
        recordedAt = try c.decodeIfPresent(Date.self, forKey: .recordedAt)
        location = try c.decodeIfPresent(CatalogLocation.self, forKey: .location)
        width = try c.decodeIfPresent(Int.self, forKey: .width)
        height = try c.decodeIfPresent(Int.self, forKey: .height)
        stars = try c.decodeIfPresent(Int.self, forKey: .stars) ?? 0
        caption = try c.decodeIfPresent(String.self, forKey: .caption) ?? ""
        people = try c.decodeIfPresent([String].self, forKey: .people) ?? []
        albumIDs = try c.decodeIfPresent(Set<UUID>.self, forKey: .albumIDs) ?? []
        flag = try c.decodeIfPresent(PickFlag.self, forKey: .flag)
        label = try c.decodeIfPresent(ColorLabel.self, forKey: .label)
        faces = try c.decodeIfPresent([FaceTag].self, forKey: .faces) ?? []
        tags = try c.decodeIfPresent(TrackTags.self, forKey: .tags)
        duration = try c.decodeIfPresent(Double.self, forKey: .duration)
        size = try c.decodeIfPresent(Int.self, forKey: .size)
    }

    static func read(from url: URL, kind: MediaKind, importedAt: Date? = nil) -> Self {
        var details = Self(importedAt: importedAt)
        let resource = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey, .fileSizeKey])
        details.recordedAt = resource?.contentModificationDate ?? resource?.creationDate
        details.size = resource?.fileSize
        guard kind == .photo,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return details }
        details.width = props[kCGImagePropertyPixelWidth] as? Int
        details.height = props[kCGImagePropertyPixelHeight] as? Int
        if (props[kCGImagePropertyOrientation] as? Int ?? 1) >= 5 { swap(&details.width, &details.height) }
        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let string = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            let date = DateFormatter()
            date.locale = Locale(identifier: "en_US_POSIX")
            date.dateFormat = "yyyy:MM:dd HH:mm:ss"
            details.recordedAt = date.date(from: string) ?? details.recordedAt
        }
        if let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any],
           let latitude = gps[kCGImagePropertyGPSLatitude] as? Double,
           let longitude = gps[kCGImagePropertyGPSLongitude] as? Double,
           abs(latitude) <= 90, abs(longitude) <= 180 {
            let south = (gps[kCGImagePropertyGPSLatitudeRef] as? String)?.uppercased() == "S"
            let west = (gps[kCGImagePropertyGPSLongitudeRef] as? String)?.uppercased() == "W"
            details.location = CatalogLocation(latitude: south ? -abs(latitude) : latitude,
                                               longitude: west ? -abs(longitude) : longitude)
        }
        return details
    }
}

struct MediaAlbum: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    var color: String?
    var icon: String?

    static let colors = ["#8b9cff", "#ff9f0a", "#30d158", "#ff375f", "#64d2ff", "#bf5af2", "#ffd60a", "#a2845e", "#2dd4bf", "#f472b6", "#ff6b35", "#94a3b8"]
    /// Os 36 ícones do Android, em SF Symbols.
    static let icons = ["bookmark.fill", "heart.fill", "star.fill", "camera.fill", "person.2.fill", "person.fill", "house.fill", "briefcase.fill", "airplane", "car.fill", "mappin", "calendar",
                        "birthday.cake.fill", "gift.fill", "music.note", "theatermasks.fill", "film", "mic.fill", "trophy.fill", "rosette", "book.fill", "graduationcap.fill", "leaf.fill", "sun.max.fill",
                        "snowflake", "umbrella.fill", "pawprint.fill", "cup.and.saucer.fill", "fork.knife", "flag.fill", "crown.fill", "diamond.fill", "ticket.fill", "paintpalette.fill", "lightbulb.fill", "paperplane.fill"]
}

/// Pasta do Arquivos (iCloud, pen drive, HD) indexada no lugar, sem copiar.
struct LinkedFolder: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var bookmark: Data
}

struct TrashEntry: Codable, Identifiable, Equatable {
    let item: MediaItem
    let details: MediaDetails
    let date: Date
    var id: UUID { item.id }
}

struct MediaCatalog: Codable, Equatable {
    var albums: [MediaAlbum] = []
    var details: [UUID: MediaDetails] = [:]
    var persons: [Person] = []
    var folders: [LinkedFolder] = []
    var trash: [TrashEntry] = []
    /// "pasta/caminho" retirados da biblioteca com o arquivo mantido.
    var hidden: Set<String> = []

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        albums = try c.decodeIfPresent([MediaAlbum].self, forKey: .albums) ?? []
        details = try c.decodeIfPresent([UUID: MediaDetails].self, forKey: .details) ?? [:]
        persons = try c.decodeIfPresent([Person].self, forKey: .persons) ?? []
        folders = try c.decodeIfPresent([LinkedFolder].self, forKey: .folders) ?? []
        trash = try c.decodeIfPresent([TrashEntry].self, forKey: .trash) ?? []
        hidden = try c.decodeIfPresent(Set<String>.self, forKey: .hidden) ?? []
    }
}

struct DuplicateCandidate: Sendable {
    let id: UUID
    let url: URL
    var photo = false
    var pixels = 0
}

enum DuplicateScan {
    static func find(_ candidates: [DuplicateCandidate]) throws -> [[UUID]] {
        let sized = try candidates.map { candidate in
            let size = try candidate.url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            return (size, candidate)
        }
        var groups: [[UUID]] = []
        for (_, matches) in Dictionary(grouping: sized, by: { $0.0 }) where matches.count > 1 {
            var hashes: [SHA256.Digest: [UUID]] = [:]
            for (_, candidate) in matches {
                try Task.checkCancellation()
                let data = try Data(contentsOf: candidate.url, options: .mappedIfSafe)
                hashes[SHA256.hash(data: data), default: []].append(candidate.id)
            }
            groups.append(contentsOf: hashes.values.filter { $0.count > 1 })
        }
        return groups
    }

    /// dHash 9×8 em cinza, como no Android.
    static func dHash(_ url: URL) -> UInt64? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 64] as CFDictionary)
        else { return nil }
        var px = [UInt8](repeating: 0, count: 72)
        let drawn = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: 9, height: 8, bitsPerComponent: 8, bytesPerRow: 9,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: 9, height: 8))
            return true
        }
        guard drawn else { return nil }
        var hash: UInt64 = 0
        for y in 0..<8 { for x in 0..<8 { hash = hash << 1 | (px[y * 9 + x] < px[y * 9 + x + 1] ? 1 : 0) } }
        return hash
    }

    static func similar(_ candidates: [DuplicateCandidate], threshold: Int = 5, progress: @Sendable (Double) -> Void = { _ in }) throws -> [[UUID]] {
        var hashes: [(UUID, UInt64)] = []
        for (i, c) in candidates.enumerated() where c.photo {
            try Task.checkCancellation()
            // Hash 0 = imagem lisa; não é prova de semelhança.
            if let h = dHash(c.url), h != 0 { hashes.append((c.id, h)) }
            if i % 16 == 0 { progress(Double(i) / Double(max(1, candidates.count))) }
        }
        var used = Set<Int>(), groups: [[UUID]] = []
        for i in hashes.indices where !used.contains(i) {
            var group = [hashes[i].0]
            for j in hashes.indices where j > i && !used.contains(j) && (hashes[i].1 ^ hashes[j].1).nonzeroBitCount <= threshold {
                group.append(hashes[j].0); used.insert(j)
            }
            if group.count > 1 { groups.append(group) }
        }
        return groups
    }
}
