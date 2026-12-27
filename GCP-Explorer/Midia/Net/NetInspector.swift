import AVFoundation
import Foundation

/// Descobre o que um link público oferece abertamente. Não contorna login, DRM, assinaturas nem proteções contra robôs.
enum NetInspector {
    /// Serviços que não publicam os arquivos: a tela explica em vez de tentar.
    private static let streaming = ["youtube.com", "youtu.be", "youtube-nocookie.com", "vimeo.com", "soundcloud.com", "spotify.com", "netflix.com", "tiktok.com", "instagram.com", "facebook.com", "fb.watch", "twitter.com", "x.com", "twitch.tv", "dailymotion.com", "dai.ly", "deezer.com", "tidal.com", "music.apple.com", "tv.apple.com", "primevideo.com", "disneyplus.com", "max.com", "hbomax.com", "globoplay.globo.com", "bilibili.com", "pandora.com", "music.amazon.com", "kwai.com", "crunchyroll.com"]

    static func isStreaming(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased()
        return streaming.contains { host == $0 || host.hasSuffix("." + $0) }
    }
    static var streamingError: NetError {
        .text("No iPhone e no iPad, cole um link direto para um arquivo de áudio ou vídeo (.mp3, .m4a, .flac, .mp4…), uma lista HLS, um podcast (RSS) ou uma página que publique a mídia abertamente. Links de serviços de streaming são baixados no app para computador.")
    }

    static func inspect(_ raw: String) async throws -> NetLinkInfo { try await inspect(try NetHTTP.validate(raw)) }

    static func inspect(_ url: URL, depth: Int = 0) async throws -> NetLinkInfo {
        try NetHTTP.check(url)
        if isStreaming(url) { throw streamingError }
        if let known = try await NetOpenSites.inspect(url) { return known }
        let reply = try await NetHTTP.probe(url)
        let path = reply.url.pathExtension.lowercased()
        let head = reply.data.prefix(4096)
        let start = (String(data: head, encoding: .utf8) ?? String(decoding: head, as: UTF8.self)).trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}").union(.whitespacesAndNewlines))
        if start.hasPrefix("#EXTM3U") { return try await playlist(reply) }
        if start.contains("<MPD") { return try dash(reply) }
        if start.range(of: "<(rss|feed|rdf:RDF)[\\s>]", options: .regularExpression) != nil { return try NetFeed.parse(reply.data, url: reply.url) }
        let html = reply.mime.contains("html") || start.range(of: "<!doctype html|<html", options: [.regularExpression, .caseInsensitive]) != nil
        if html { return try await page(reply, depth: depth) }
        let name = reply.filename ?? (reply.url.lastPathComponent.removingPercentEncoding ?? reply.url.lastPathComponent)
        let named = reply.filename.map { ($0 as NSString).pathExtension.lowercased() } ?? path
        let ext = extensionFor(mime: reply.mime, name: named, sniff: NetMedia.sniff(reply.data))
        guard let ext else { throw streamingError }
        return try await direct(reply, name: name, ext: ext)
    }

    private static func extensionFor(mime: String, name: String, sniff: String?) -> String? {
        // O nome manda quando combina com o conteúdo; senão, conteúdo e tipo decidem.
        if NetMedia.isMedia(name), sniff != nil || mime.hasPrefix("audio/") || mime.hasPrefix("video/") || mime.contains("octet-stream") || mime.isEmpty {
            let audioName = NetMedia.isAudio(name), real = sniff.map(NetMedia.isAudio)
            if real == nil || real == audioName || sniff == "mp4" || sniff == "ogg" || sniff == "webm" { return name }
        }
        if let m = NetMedia.mimeExt[mime] { return m }
        return sniff
    }

    private static func direct(_ r: NetReply, name: String, ext: String) async throws -> NetLinkInfo {
        var info = NetLinkInfo(title: NetMedia.stem(name.isEmpty ? L("Mídia") : name), url: r.url)
        info.uploader = r.url.host ?? ""
        var s = NetSource(url: r.url, ext: ext, size: r.size)
        s.hasVideo = NetMedia.isVideo(ext)
        if NetMedia.playable(ext) { await enrich(&info, &s) }
        info.sources = [s]
        return info
    }

    /// Duração, resolução, capa e etiquetas lidas do próprio arquivo, com prazo curto.
    private static func enrich(_ info: inout NetLinkInfo, _ s: inout NetSource) async {
        struct Found: Sendable { var duration = 0.0, height = 0, audio = "", video = false, sound = false, title: String?, artist: String?, album: String? }
        let url = s.url
        let found: Found? = await withTaskGroup(of: Found?.self) { g in
            g.addTask {
                let a = AVURLAsset(url: url)
                var f = Found()
                guard let d = try? await a.load(.duration) else { return nil }
                f.duration = d.isNumeric ? d.seconds : 0
                if let v = try? await a.loadTracks(withMediaType: .video).first, let (size, t) = try? await v.load(.naturalSize, .preferredTransform) {
                    f.video = true; f.height = Int(abs(size.applying(t).height).rounded())
                }
                if let t = try? await a.loadTracks(withMediaType: .audio).first {
                    f.sound = true
                    if let d = try? await t.load(.formatDescriptions).first, let b = CMAudioFormatDescriptionGetStreamBasicDescription(d)?.pointee {
                        let rate = (try? await t.load(.estimatedDataRate)) ?? 0
                        f.audio = [codecName(b.mFormatID), rate > 0 ? "\(Int(rate / 1000)) kbps" : "", b.mSampleRate > 0 ? String(format: "%.1f kHz", b.mSampleRate / 1000) : ""].filter { !$0.isEmpty }.joined(separator: " · ")
                    }
                }
                for m in (try? await a.load(.commonMetadata)) ?? [] {
                    guard let v = try? await m.load(.stringValue), !v.isEmpty else { continue }
                    switch m.commonKey { case .commonKeyTitle?: f.title = v; case .commonKeyArtist?: f.artist = v; case .commonKeyAlbumName?: f.album = v; default: break }
                }
                return f
            }
            g.addTask { try? await Task.sleep(for: .seconds(8)); return nil }
            let r = await g.next() ?? nil
            g.cancelAll()
            return r
        }
        guard let f = found else { return }
        info.duration = f.duration; info.audioDetail = f.audio
        if let t = f.title { info.title = t }
        if let a = f.artist { info.uploader = a; info.tags.artist = a }
        info.tags.album = f.album
        if f.video || f.sound { s.hasVideo = f.video; s.hasAudio = f.sound; s.height = f.height }
        if !f.video, f.sound, s.ext == "mp4" { s.ext = "m4a" }
    }
    private static func codecName(_ id: AudioFormatID) -> String {
        switch id {
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: "AAC"
        case kAudioFormatMPEGLayer3: "MP3"
        case kAudioFormatFLAC: "FLAC"
        case kAudioFormatAppleLossless: "ALAC"
        case kAudioFormatLinearPCM: "PCM"
        case kAudioFormatOpus: "Opus"
        case kAudioFormatAC3: "AC-3"
        default: ""
        }
    }

    private static func playlist(_ r: NetReply) async throws -> NetLinkInfo {
        let text = r.text
        var info = NetLinkInfo(title: NetMedia.stem(r.url.lastPathComponent.removingPercentEncoding ?? "HLS"), url: r.url)
        info.uploader = r.url.host ?? ""
        if NetHLS.isMaster(text) {
            let m = try NetHLS.master(text, base: r.url)
            guard let first = m.sources.first(where: \.hasVideo) ?? m.sources.first else { throw NetError.text("A lista de reprodução está vazia.") }
            // Uma variante aberta já revela proteção, transmissão ao vivo e duração.
            let body = String(decoding: try await NetHTTP.data(first.url, max: 32 << 20), as: UTF8.self)
            info.duration = try NetHLS.media(body, base: first.url).duration
            info.sources = m.sources; info.subtitles = m.subtitles
            return info
        }
        if text.contains("#EXT-X-TARGETDURATION") || text.contains("#EXT-X-MEDIA-SEQUENCE") {
            let stream = try NetHLS.media(text, base: r.url)
            info.duration = stream.duration
            let ext = stream.segments.last?.url.pathExtension.lowercased() ?? ""
            let audio = ["aac", "mp3", "m4a", "ac3"].contains(ext)
            info.sources = [NetSource(url: r.url, kind: .hls, ext: audio ? "m4a" : "mp4", hasVideo: !audio)]
            return info
        }
        // M3U comum: lista de arquivos.
        var title = "", seconds = 0.0
        for l in text.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if l.hasPrefix("#EXTINF:") {
                let p = l.dropFirst(8).split(separator: ",", maxSplits: 1)
                seconds = max(0, Double(p.first ?? "") ?? 0); title = p.count > 1 ? String(p[1]) : ""
            } else if !l.isEmpty, !l.hasPrefix("#"), let u = URL(string: l, relativeTo: r.url)?.absoluteURL, (try? NetHTTP.check(u)) != nil {
                info.entries.append(entry(u, title: title, duration: seconds)); title = ""; seconds = 0
            }
        }
        guard info.isPlaylist else { throw NetError.text("A lista de reprodução está vazia.") }
        return info
    }
    static func entry(_ u: URL, title: String = "", duration: Double = 0) -> NetEntry {
        let name = u.lastPathComponent.removingPercentEncoding ?? u.lastPathComponent, ext = u.pathExtension.lowercased()
        var e = NetEntry(title: title.isEmpty ? NetMedia.stem(name) : title, url: u, duration: duration)
        if NetMedia.isMedia(ext) { e.sources = [NetSource(url: u, ext: ext, hasVideo: NetMedia.isVideo(ext))] }
        return e
    }

    private static func dash(_ r: NetReply) throws -> NetLinkInfo {
        let d = try NetDASH.parse(r.data, manifest: r.url)
        var info = NetLinkInfo(title: NetMedia.stem(r.url.lastPathComponent), url: r.url)
        info.uploader = r.url.host ?? ""; info.duration = d.duration
        info.sources = d.sources(r.url); info.subtitles = d.subtitles(r.url)
        guard !info.sources.isEmpty else { throw NetError.text("Nenhuma faixa de áudio ou vídeo compatível nesta transmissão.") }
        return info
    }

    // MARK: Páginas

    private struct Candidate { var sources: [NetSource] = []; var subtitles: [NetSubtitle] = []; var title = ""; var thumb: URL?; var duration = 0.0 }

    private static func page(_ r: NetReply, depth: Int) async throws -> NetLinkInfo {
        let html = r.text, tags = NetHTML.tags(html), base = r.url
        func abs(_ s: String?) -> URL? {
            guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
            guard let u = URL(string: s, relativeTo: base)?.absoluteURL, (try? NetHTTP.check(u)) != nil, !isStreaming(u) else { return nil }
            return u
        }
        var meta: [String: String] = [:]
        for t in tags where t.name == "meta" { if let k = (t.attrs["property"] ?? t.attrs["name"])?.lowercased(), let v = t.attrs["content"], meta[k] == nil { meta[k] = v } }
        var title = meta["og:title"] ?? meta["twitter:title"] ?? NetHTML.title(html) ?? base.host ?? ""
        var thumb = abs(meta["og:image:secure_url"] ?? meta["og:image"] ?? meta["twitter:image"])
        var uploader = meta["og:site_name"] ?? meta["author"] ?? base.host ?? ""
        var list: [Candidate] = [], seen = Set<URL>()

        func source(_ u: URL, type: String?, attrs: [String: String] = [:], video: Bool) -> NetSource? {
            let ext = u.pathExtension.lowercased(), mime = (type ?? "").lowercased().split(separator: ";").first.map(String.init) ?? ""
            if mime.contains("html") || mime.contains("flash") { return nil }
            var s = NetSource(url: u, ext: NetMedia.isMedia(ext) ? ext : NetMedia.mimeExt[mime] ?? (video ? "mp4" : "mp3"))
            if ext == "m3u8" || mime.contains("mpegurl") { s.kind = .hls }
            if ext == "mpd" || mime.contains("dash") { s.kind = .dash }
            s.hasVideo = s.kind != .direct ? video : (NetMedia.isMedia(ext) || NetMedia.mimeExt[mime] != nil ? NetMedia.isVideo(s.ext) : video)
            let size = attrs["size"] ?? attrs["res"] ?? attrs["label"] ?? attrs["title"] ?? ""
            s.height = Int(size.filter(\.isNumber)) ?? 0
            if s.height > 4400 { s.height = 0 }
            s.label = attrs["label"] ?? ""
            return s
        }
        func push(_ c: Candidate) {
            let fresh = c.sources.filter { seen.insert($0.url).inserted }
            guard !fresh.isEmpty else { return }
            var c = c; c.sources = fresh; list.append(c)
        }
        // 1. <video>/<audio> com <source> e <track>
        var open: Candidate?, video = true
        for t in tags {
            switch t.name {
            case "video", "audio":
                if t.closing { if let c = open { push(c) }; open = nil; continue }
                if let c = open { push(c) }
                video = t.name == "video"
                var c = Candidate()
                c.title = t.attrs["title"] ?? t.attrs["aria-label"] ?? ""; c.thumb = abs(t.attrs["poster"])
                if let u = abs(t.attrs["src"]), let s = source(u, type: t.attrs["type"], video: video) { c.sources.append(s) }
                open = c
            case "source" where open != nil:
                if let u = abs(t.attrs["src"]), let s = source(u, type: t.attrs["type"], attrs: t.attrs, video: video) { open?.sources.append(s) }
            case "track" where open != nil:
                if ["subtitles", "captions", ""].contains(t.attrs["kind"]?.lowercased() ?? ""), let u = abs(t.attrs["src"]) {
                    open?.subtitles.append(NetSubtitle(url: u, language: t.attrs["srclang"] ?? "und", name: t.attrs["label"] ?? ""))
                }
            default: break
            }
        }
        if let c = open { push(c) }
        // 2. JSON-LD
        func walk(_ o: Any) {
            if let a = o as? [Any] { a.forEach(walk); return }
            guard let d = o as? [String: Any] else { return }
            if let u = abs(d["contentUrl"] as? String) {
                let type = d["@type"] as? String ?? "", ext = u.pathExtension.lowercased()
                if type != "ImageObject", NetMedia.isMedia(ext) || NetMedia.playlistExt.contains(ext) || ["VideoObject", "AudioObject"].contains(type), let s = source(u, type: d["encodingFormat"] as? String, video: type != "AudioObject") {
                    var c = Candidate(sources: [s])
                    c.title = d["name"] as? String ?? ""
                    c.thumb = abs(d["thumbnailUrl"] as? String ?? (d["thumbnailUrl"] as? [String])?.first)
                    c.duration = NetDASH.isoDuration(d["duration"] as? String ?? "")
                    push(c)
                }
            }
            for (k, v) in d where k != "contentUrl" && (v is [Any] || v is [String: Any]) { walk(v) }
        }
        NetHTML.jsonLD(html).forEach(walk)
        // 3. Open Graph / Twitter
        for (keys, type, isVideo) in [(["og:video:secure_url", "og:video:url", "og:video"], "og:video:type", true), (["og:audio:secure_url", "og:audio:url", "og:audio"], "og:audio:type", false), (["twitter:player:stream"], "twitter:player:stream:content_type", true)] {
            guard let u = keys.compactMap({ abs(meta[$0]) }).first else { continue }
            let ext = u.pathExtension.lowercased()
            // Sem tipo nem extensão de mídia, costuma ser uma página de player.
            guard NetMedia.isMedia(ext) || NetMedia.playlistExt.contains(ext) || meta[type] != nil, let s = source(u, type: meta[type], video: isVideo) else { continue }
            if list.count == 1, list[0].sources.contains(where: { $0.hasVideo == s.hasVideo }) { continue }
            push(Candidate(sources: [s], duration: Double(meta["og:video:duration"] ?? meta["video:duration"] ?? "") ?? 0))
        }
        // 4. Links para arquivos (índices de pasta, páginas de acervo)
        if list.isEmpty {
            for t in tags where t.name == "a" && !t.closing {
                guard let u = abs(t.attrs["href"]), NetMedia.isMedia(u.pathExtension.lowercased()) || u.pathExtension.lowercased() == "m3u8", let s = source(u, type: nil, video: true) else { continue }
                push(Candidate(sources: [s]))
                if list.count >= 500 { break }
            }
        }
        // 5. oEmbed oficial da página: título, capa e, às vezes, o player aberto
        if list.isEmpty, depth < 2, let link = tags.first(where: { $0.name == "link" && ($0.attrs["type"] ?? "").contains("json+oembed") }), let u = abs(link.attrs["href"]), let o = try? await NetHTTP.json(u) {
            title = o["title"] as? String ?? title; uploader = o["author_name"] as? String ?? uploader
            thumb = abs(o["thumbnail_url"] as? String) ?? thumb
            if let frame = (o["html"] as? String).map(NetHTML.tags)?.first(where: { ["iframe", "video", "audio"].contains($0.name) }), let src = abs(frame.attrs["src"]), src != base,
               var info = try? await inspect(src, depth: depth + 1) {
                info.title = title; info.uploader = uploader; info.thumbnail = thumb ?? info.thumbnail
                return info
            }
        }
        // 6. Podcast anunciado pela página
        if list.isEmpty, depth < 2, let feed = tags.first(where: { $0.name == "link" && ($0.attrs["type"] ?? "").contains("rss+xml") }), let u = abs(feed.attrs["href"]), u != base,
           let info = try? await inspect(u, depth: depth + 1) { return info }
        guard let first = list.first else { throw streamingError }

        if list.count > 1 {
            var info = NetLinkInfo(title: title, url: base)
            info.uploader = uploader; info.thumbnail = thumb
            info.entries = list.map { c in
                let u = c.sources[0].url
                var e = entry(u, title: c.title, duration: c.duration)
                e.thumbnail = c.thumb; e.subtitles = c.subtitles
                // Listas precisam ser abertas para mostrar as versões.
                e.sources = c.sources.contains { $0.kind != .direct } ? [] : c.sources
                return e
            }
            return info
        }
        var info: NetLinkInfo
        if first.sources.count == 1 || first.sources.contains(where: { $0.kind != .direct }) {
            let s = first.sources.first { $0.kind != .direct } ?? first.sources[0]
            info = try await inspect(s.url, depth: depth + 1)
            info.title = title
        } else {
            info = NetLinkInfo(title: title, url: base)
            info.sources = first.sources
            if var s = first.sources.first(where: { NetMedia.playable($0.ext) }), let i = info.sources.firstIndex(of: s) {
                let known = s.height
                await enrich(&info, &s)
                if known > 0 { s.height = known }
                info.sources[i] = s; info.title = title
            }
        }
        info.uploader = uploader; info.thumbnail = first.thumb ?? thumb ?? info.thumbnail
        if info.duration == 0 { info.duration = first.duration }
        info.subtitles += first.subtitles
        return info
    }
}

/// Podcasts: RSS 2.0 (com itunes:) e Atom com enclosure.
final class NetFeed: NSObject, XMLParserDelegate {
    private struct Item { var title = "", summary = "", url: URL?, type = "", size: Int64 = 0, duration = 0.0, image: URL?, date = "", author = "", number: Int? }
    private var items: [Item] = [], item: Item?, title = "", author = "", image: URL?, text = "", path: [String] = []
    private let base: URL
    private init(_ base: URL) { self.base = base }

    static func parse(_ data: Data, url: URL) throws -> NetLinkInfo {
        let f = NetFeed(url), p = XMLParser(data: data)
        p.delegate = f
        let ok = p.parse()
        let usable = f.items.filter { $0.url != nil }
        guard ok || !usable.isEmpty else { throw NetError.text("Não foi possível ler este podcast (RSS inválido).") }
        guard !usable.isEmpty else { throw NetError.text("Este feed não tem episódios com áudio ou vídeo.") }
        var info = NetLinkInfo(title: f.title.isEmpty ? url.host ?? "RSS" : f.title, url: url)
        info.uploader = f.author; info.thumbnail = f.image
        info.entries = usable.compactMap { i in
            guard let u = i.url else { return nil }
            var ext = u.pathExtension.lowercased()
            if !NetMedia.isMedia(ext) { ext = NetMedia.mimeExt[i.type.lowercased()] ?? "mp3" }
            var e = NetEntry(title: i.title.isEmpty ? NetMedia.stem(u.lastPathComponent) : i.title, url: u, duration: i.duration)
            e.thumbnail = i.image ?? f.image; e.detail = i.date
            e.sources = [NetSource(url: u, ext: ext, size: i.size, hasVideo: i.type.hasPrefix("video") || NetMedia.isVideo(ext))]
            e.tags = NetTags(artist: i.author.isEmpty ? (f.author.isEmpty ? f.title : f.author) : i.author, album: f.title, track: i.number)
            return e
        }
        return info
    }
    private func link(_ s: String?) -> URL? {
        guard let u = s.flatMap({ URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: base)?.absoluteURL }), (try? NetHTTP.check(u)) != nil else { return nil }
        return u
    }
    func parser(_: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        path.append(name); text = ""
        switch name {
        case "item", "entry": item = Item()
        case "enclosure": if item?.url == nil { item?.url = link(a["url"]); item?.type = a["type"] ?? ""; item?.size = Int64(a["length"] ?? "") ?? 0 }
        case "media:content": if item?.url == nil, let t = a["type"], t.hasPrefix("audio") || t.hasPrefix("video") { item?.url = link(a["url"]); item?.type = t; item?.size = Int64(a["fileSize"] ?? "") ?? 0 }
        case "link": if a["rel"] == "enclosure", item?.url == nil { item?.url = link(a["href"]); item?.type = a["type"] ?? ""; item?.size = Int64(a["length"] ?? "") ?? 0 }
        case "itunes:image": if item != nil { item?.image = link(a["href"]) } else { image = link(a["href"]) }
        default: break
        }
    }
    func parser(_: XMLParser, foundCharacters s: String) { text += s }
    func parser(_: XMLParser, foundCDATA d: Data) { text += String(decoding: d, as: UTF8.self) }
    func parser(_: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        path.removeLast()
        let v = NetHTML.strip(text), parent = path.last ?? ""
        text = ""
        switch name {
        case "item", "entry": if let i = item { items.append(i) }; item = nil
        case "title": if parent == "item" || parent == "entry" { item?.title = v } else if parent == "channel" || parent == "feed" { title = v }
        case "itunes:author", "author": if item != nil { if !v.isEmpty { item?.author = v } } else if author.isEmpty { author = v }
        case "itunes:duration": item?.duration = NetMedia.seconds(v)
        case "itunes:episode": item?.number = Int(v)
        case "pubDate", "published": item?.date = Self.day(v)
        case "url" where parent == "image": if image == nil { image = link(v) }
        default: break
        }
    }
    private static func day(_ s: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for p in ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz", "yyyy-MM-dd'T'HH:mm:ssZZZZZ"] {
            f.dateFormat = p
            if let d = f.date(from: s) { return d.formatted(date: .abbreviated, time: .omitted) }
        }
        return s
    }
}

/// Acervos com API pública oficial de arquivos.
enum NetOpenSites {
    static func inspect(_ url: URL) async throws -> NetLinkInfo? {
        let host = (url.host ?? "").lowercased(), parts = url.path.split(separator: "/").map(String.init)
        if host == "archive.org" || host == "www.archive.org", parts.count >= 2, ["details", "embed"].contains(parts[0]) || (parts[0] == "download" && parts.count == 2) {
            return try await archive(parts[1])
        }
        if host.hasSuffix("wikimedia.org") || host.hasSuffix("wikipedia.org"), let title = wikiFile(url) { return try await commons(title) }
        if let id = peerTubeID(parts) { return try await peerTube(url, id) }
        return nil
    }

    // MARK: Internet Archive
    static func archive(_ id: String) async throws -> NetLinkInfo {
        guard id.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil, let api = URL(string: "https://archive.org/metadata/" + id) else { throw NetError.text("Link inválido.") }
        return try archive(id, json: try await NetHTTP.json(api))
    }
    static func archive(_ id: String, json: [String: Any]) throws -> NetLinkInfo {
        let meta = json["metadata"] as? [String: Any] ?? [:]
        func value(_ d: [String: Any], _ k: String) -> String? { (d[k] as? String ?? (d[k] as? [Any])?.first.map { "\($0)" }).flatMap { $0.isEmpty ? nil : $0 } }
        if json["is_dark"] as? Bool == true || value(meta, "access-restricted-item") == "true" || value(meta, "access-restricted") == "true" { throw NetError.text("Este item do acervo tem acesso restrito e não pode ser baixado.") }
        guard let page = URL(string: "https://archive.org/details/" + id), let files = json["files"] as? [[String: Any]], !files.isEmpty else { throw NetError.text("Item não encontrado no Internet Archive.") }
        let creator = value(meta, "creator"), album = value(meta, "title") ?? id, year = Int((value(meta, "year") ?? value(meta, "date") ?? "").prefix(4))
        var info = NetLinkInfo(title: album, url: page)
        info.uploader = creator ?? "Internet Archive"
        info.thumbnail = URL(string: "https://archive.org/services/img/" + id)
        func link(_ name: String) -> URL? {
            var set = CharacterSet.urlPathAllowed; set.remove(charactersIn: ";?#")
            return name.addingPercentEncoding(withAllowedCharacters: set).flatMap { URL(string: "https://archive.org/download/\(id)/\($0)") }
        }
        struct Group { var entry: NetEntry; var order: String }
        var groups: [String: Group] = [:], subs: [(String, NetSubtitle)] = []
        for f in files {
            guard let name = value(f, "name"), value(f, "private") != "true", let u = link(name) else { continue }
            let ext = (name as NSString).pathExtension.lowercased(), original = value(f, "original") ?? name
            let key = ((value(f, "source") == "derivative" ? original : name) as NSString).deletingPathExtension
            if ["srt", "vtt"].contains(ext) {
                let stem = (name as NSString).deletingPathExtension, tail = stem.split(separator: ".").last.map(String.init) ?? ""
                subs.append((stem, NetSubtitle(url: u, language: (2...5).contains(tail.count) && stem.contains(".") ? tail : "und", name: "")))
                continue
            }
            guard NetMedia.isMedia(ext) else { continue }
            var s = NetSource(url: u, ext: ext, height: Int(value(f, "height") ?? "") ?? 0, bitrate: Int((Double(value(f, "bitrate") ?? "") ?? 0) * 1000), size: Int64(value(f, "size") ?? "") ?? 0)
            s.hasVideo = NetMedia.isVideo(ext); s.label = value(f, "format") ?? ""
            var g = groups[key] ?? Group(entry: NetEntry(title: NetMedia.stem((name as NSString).lastPathComponent), url: u), order: name)
            if let t = value(f, "title") { g.entry.title = t }
            g.entry.duration = max(g.entry.duration, NetMedia.seconds(value(f, "length")))
            g.entry.sources.append(s)
            g.entry.tags = NetTags(artist: value(f, "artist") ?? value(f, "creator") ?? g.entry.tags.artist ?? creator, album: value(f, "album") ?? g.entry.tags.album ?? album,
                                   track: value(f, "track").flatMap { Int($0.split(separator: "/").first ?? "") } ?? g.entry.tags.track, year: year)
            groups[key] = g
        }
        // Versões mal agrupadas do mesmo áudio (nomes "_64kb", "_vbr") ficam junto do original.
        for key in groups.keys.sorted() {
            guard let r = key.range(of: "_(64kb|vbr|128kb|512kb)$", options: .regularExpression), let g = groups[key], groups[String(key[..<r.lowerBound])] != nil else { continue }
            groups[String(key[..<r.lowerBound])]?.entry.sources += g.entry.sources
            groups[key] = nil
        }
        for (stem, s) in subs { for key in groups.keys where stem == key || stem.hasPrefix(key + ".") { groups[key]?.entry.subtitles.append(s) } }
        let list = groups.values.sorted { a, b in
            if let x = a.entry.tags.track, let y = b.entry.tags.track, x != y { return x < y }
            return a.order.localizedStandardCompare(b.order) == .orderedAscending
        }.map(\.entry)
        guard let first = list.first else { throw NetError.text("Este item do acervo não tem áudio nem vídeo.") }
        if list.count > 1 {
            info.entries = list.map { var e = $0; e.thumbnail = info.thumbnail; return e }
            return info
        }
        var one = NetLinkInfo(entry: first, uploader: info.uploader)
        one.title = album; one.url = page; one.thumbnail = info.thumbnail; one.tags.album = nil
        return one
    }

    // MARK: Wikimedia Commons
    private static func wikiFile(_ url: URL) -> String? {
        let full = url.path + "#" + (url.fragment ?? "")
        guard let r = full.range(of: "(File|Ficheiro|Arquivo|Archivo|Fichier|Datei):[^#]+", options: .regularExpression) else { return nil }
        let name = full[r].split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
        return NetMedia.isMedia((name as NSString).pathExtension.lowercased()) ? name.replacingOccurrences(of: "_", with: " ") : nil
    }
    private static func commons(_ name: String) async throws -> NetLinkInfo {
        var c = URLComponents(string: "https://commons.wikimedia.org/w/api.php")
        c?.queryItems = ["action": "query", "format": "json", "formatversion": "2", "prop": "videoinfo", "titles": "File:" + name, "viprop": "url|size|mime|extmetadata|derivatives|timedtext", "viurlwidth": "640"].map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let api = c?.url else { throw NetError.text("Link inválido.") }
        return try commons(name, json: try await NetHTTP.json(api))
    }
    static func commons(_ name: String, json: [String: Any]) throws -> NetLinkInfo {
        let page = ((json["query"] as? [String: Any])?["pages"] as? [[String: Any]])?.first
        guard let v = (page?["videoinfo"] as? [[String: Any]])?.first, let main = (v["url"] as? String).flatMap({ URL(string: $0) }) else { throw NetError.text("Arquivo não encontrado no Wikimedia Commons.") }
        var info = NetLinkInfo(title: NetMedia.stem(name), url: (v["descriptionurl"] as? String).flatMap { URL(string: $0) } ?? main)
        let ext = v["extmetadata"] as? [String: Any] ?? [:]
        func field(_ k: String) -> String { NetHTML.strip((ext[k] as? [String: Any])?["value"] as? String ?? "") }
        info.uploader = [field("Artist"), field("LicenseShortName")].filter { !$0.isEmpty }.joined(separator: " · ")
        info.thumbnail = (v["thumburl"] as? String).flatMap { URL(string: $0) }
        info.duration = v["duration"] as? Double ?? 0
        info.tags.artist = field("Artist").isEmpty ? nil : field("Artist")
        let height = v["height"] as? Int ?? 0, audio = height == 0
        var original = NetSource(url: main, ext: main.pathExtension.lowercased(), height: height, size: Int64(v["size"] as? Int ?? 0), hasVideo: !audio)
        original.label = "Original"
        info.sources = [original]
        for d in v["derivatives"] as? [[String: Any]] ?? [] {
            guard let u = (d["src"] as? String).flatMap({ URL(string: $0) }), u != main else { continue }
            let type = (d["type"] as? String ?? "").split(separator: ";").first.map(String.init) ?? ""
            let e = NetMedia.isMedia(u.pathExtension.lowercased()) ? u.pathExtension.lowercased() : NetMedia.mimeExt[type] ?? ""
            guard !e.isEmpty else { continue }
            let h = d["height"] as? Int ?? 0
            info.sources.append(NetSource(url: u, ext: e, height: h, bitrate: d["bandwidth"] as? Int ?? 0, hasVideo: !audio && h > 0))
        }
        for t in v["timedtext"] as? [[String: Any]] ?? [] {
            guard let u = (t["src"] as? String).flatMap({ URL(string: $0) }) else { continue }
            info.subtitles.append(NetSubtitle(url: u, language: t["srclang"] as? String ?? "und", name: t["label"] as? String ?? ""))
        }
        return info
    }

    // MARK: PeerTube (federado; respeita downloadEnabled)
    private static func peerTubeID(_ p: [String]) -> String? {
        let ok = "^([0-9a-f]{8}-[0-9a-f-]{27}|[1-9A-HJ-NP-Za-km-z]{22})$"
        if p.count == 2, p[0] == "w", p[1].range(of: ok, options: .regularExpression) != nil { return p[1] }
        if p.count == 3, p[0] == "videos", ["watch", "embed"].contains(p[1]), p[2].range(of: ok, options: .regularExpression) != nil { return p[2] }
        return nil
    }
    private static func peerTube(_ url: URL, _ id: String) async throws -> NetLinkInfo? {
        guard let api = URL(string: "/api/v1/videos/" + id, relativeTo: url)?.absoluteURL, let j = try? await NetHTTP.json(api), j["uuid"] != nil else { return nil }
        var info = try peerTube(url, json: j)
        if info.sources.count == 1, info.sources[0].kind == .hls, let hls = try? await NetInspector.inspect(info.sources[0].url) { info.sources = hls.sources }
        if let caps = URL(string: "/api/v1/videos/" + id + "/captions", relativeTo: url)?.absoluteURL, let c = try? await NetHTTP.json(caps) {
            info.subtitles = (c["data"] as? [[String: Any]] ?? []).compactMap { d in
                let l = d["language"] as? [String: Any]
                guard let p = d["fileUrl"] as? String ?? d["captionPath"] as? String, let u = URL(string: p, relativeTo: url)?.absoluteURL else { return nil }
                return NetSubtitle(url: u, language: l?["id"] as? String ?? "und", name: l?["label"] as? String ?? "")
            }
        }
        return info
    }
    static func peerTube(_ url: URL, json j: [String: Any]) throws -> NetLinkInfo {
        if j["downloadEnabled"] as? Bool == false { throw NetError.text("O autor deste vídeo desativou o download.") }
        if j["isLive"] as? Bool == true { throw NetError.text("Transmissão ao vivo: só dá para baixar depois que ela terminar.") }
        var info = NetLinkInfo(title: j["name"] as? String ?? "PeerTube", url: url)
        info.uploader = (j["account"] as? [String: Any])?["displayName"] as? String ?? url.host ?? ""
        info.duration = Double(j["duration"] as? Int ?? 0)
        info.thumbnail = (j["previewPath"] as? String).flatMap { URL(string: $0, relativeTo: url)?.absoluteURL }
        var files = j["files"] as? [[String: Any]] ?? []
        if files.isEmpty { files = (j["streamingPlaylists"] as? [[String: Any]] ?? []).flatMap { $0["files"] as? [[String: Any]] ?? [] } }
        info.sources = files.compactMap { f in
            guard let u = (f["fileDownloadUrl"] as? String ?? f["fileUrl"] as? String).flatMap({ URL(string: $0) }), (try? NetHTTP.check(u)) != nil else { return nil }
            let h = (f["resolution"] as? [String: Any])?["id"] as? Int ?? 0
            var s = NetSource(url: u, ext: u.pathExtension.isEmpty ? "mp4" : u.pathExtension.lowercased(), height: h, size: Int64(f["size"] as? Int ?? 0), hasVideo: h > 0)
            // HLS do PeerTube 6+ pode separar o som em arquivo próprio.
            s.hasAudio = f["hasAudio"] as? Bool ?? true
            return s
        }
        if info.sources.contains(where: { $0.hasVideo && !$0.hasAudio }) || info.sources.isEmpty,
           let u = (j["streamingPlaylists"] as? [[String: Any]])?.first?["playlistUrl"] as? String, let hls = URL(string: u) {
            info.sources = [NetSource(url: hls, kind: .hls, ext: "mp4")]
        }
        guard !info.sources.isEmpty else { throw NetError.text("Nenhuma faixa de áudio ou vídeo compatível nesta transmissão.") }
        return info
    }
}
