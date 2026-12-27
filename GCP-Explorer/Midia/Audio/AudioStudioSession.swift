import SwiftUI

/// Projeto salvo em AudioStudio/Projects/<id>/doc.json, ao lado dos áudios brutos que ele usa.
struct AudioProjectFile: Codable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var item: UUID?
    var doc: AudioEditDoc
    var original: AudioEditDoc
    var updated = Date()
    var tags: [String: String]? = nil
    var edited: Bool { doc != original }
    var folder: URL { Self.root.appendingPathComponent(id.uuidString, isDirectory: true) }
    static var root: URL { AudioPaths.studio.appendingPathComponent("Projects", isDirectory: true) }

    func save() throws { try JSONEncoder().encode(self).write(to: folder.appendingPathComponent("doc.json"), options: .atomic) }
    static func all() -> [AudioProjectFile] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { try? JSONDecoder().decode(Self.self, from: Data(contentsOf: $0.appendingPathComponent("doc.json"))) }.sorted { $0.updated > $1.updated }
    }
    /// Abre um arquivo qualquer como projeto novo.
    static func create(from url: URL, name: String, item: UUID?, markers: [AudioMarkItem] = [], progress: AudioDecode.Progress?) async throws -> AudioProjectFile {
        try await audioDetached {
            let id = UUID(), folder = root.appendingPathComponent(id.uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            do {
                let raw = folder.appendingPathComponent("s0.gcpraw")
                try await AudioDecode.raw(url, to: raw, progress: progress)
                let f = try AudioRawFile(raw)
                guard f.frames > 0 else { throw AudioStudioError.empty }
                var d = AudioEditDoc(sampleRate: f.sampleRate, channels: min(2, f.channelCount), clips: [AudioClipItem(source: "s0.gcpraw", frames: f.frames)])
                d.markers = markers
                let p = AudioProjectFile(id: id, name: name, item: item, doc: d, original: d)
                try p.save()
                return p
            } catch { try? FileManager.default.removeItem(at: folder); throw error }
        }
    }
    /// Apaga projetos sem edição e, dos editados, os mais antigos além do limite.
    static func prune(keeping: UUID?, limit: Int = 20) {
        var kept = 0
        for p in all() where p.id != keeping {
            if p.edited { kept += 1 }
            if !p.edited || kept > limit { try? FileManager.default.removeItem(at: p.folder) }
        }
    }
}

/// Estado do editor: documento, seleção, desfazer, zoom, efeitos e exportação.
@MainActor
final class AudioStudioSession: ObservableObject {
    @Published private(set) var project: AudioProjectFile?
    @Published private(set) var doc = AudioEditDoc(sampleRate: 48000, channels: 1)
    @Published var selection: Range<Int>?
    @Published var start = 0.0           // primeira amostra visível
    @Published var perPoint = 1000.0     // amostras por ponto
    @Published var width = 600.0
    @Published var magnet = true
    @Published var snapZero = true
    @Published var loop = false
    @Published private(set) var resumed = false
    @Published private(set) var recents: [AudioProjectFile] = []
    @Published var clipboardFrames = 0
    let player = AudioStudioPlayer()
    let library: MediaLibrary
    private(set) var sources: [String: AudioRawFile] = [:]
    private(set) var peaks: [String: AudioPeakMap] = [:]
    @Published private(set) var peaksVersion = 0
    private var undoStack: [AudioEditDoc] = [], redoStack: [AudioEditDoc] = []
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    private var clipboard: [AudioClipItem] = []
    private var saveTask: Task<Void, Never>?, gesture: AudioEditDoc?

    init(library: MediaLibrary) { self.library = library }

    var isOpen: Bool { project != nil }
    var name: String { project?.name ?? L("Sem título") }
    var item: MediaItem? { project?.item.flatMap { library.item($0) } }
    var renderer: AudioEditRenderer { AudioEditRenderer(doc: doc, sources: sources) }
    var rate: Double { doc.sampleRate }
    /// Seleção ou o áudio inteiro.
    var target: Range<Int> { selection ?? 0..<doc.frames }

    // MARK: Abrir e salvar

    func open(_ item: MediaItem, fresh: Bool = false) {
        let url = library.file(for: item)
        Busy.shared.run("Abrindo o áudio…") { [self] in
            let saved = fresh ? nil : await Task.detached { AudioProjectFile.all().first { $0.item == item.id && $0.edited } }.value
            if let saved { try await load(saved); resumed = true; return }
            let stem = AudioPaths.stem(item.originalName)
            let p = try await AudioProjectFile.create(from: url, name: stem, item: item.id) { v in Task { @MainActor in Busy.shared.progress = v * 0.9 } }
            try await load(p); resumed = false
        }
    }
    func open(url: URL, name: String, markers: [AudioMarkItem] = [], removing: Bool = false) {
        Busy.shared.run("Abrindo o áudio…") { [self] in
            let p = try await AudioProjectFile.create(from: url, name: name, item: nil, markers: markers) { v in Task { @MainActor in Busy.shared.progress = v * 0.9 } }
            if removing { AudioPaths.discard(url) }
            try await load(p); resumed = false
        }
    }
    func resume(_ p: AudioProjectFile) {
        Busy.shared.run("Abrindo o áudio…") { [self] in try await load(p); resumed = true }
    }
    private func load(_ p: AudioProjectFile) async throws {
        player.tearDown(); saveNow()
        let (files, maps) = try await audioDetached { () -> ([String: AudioRawFile], [String: AudioPeakMap]) in
            AudioProjectFile.prune(keeping: p.id)
            var f: [String: AudioRawFile] = [:], m: [String: AudioPeakMap] = [:]
            let used = p.doc.sourceNames.union(p.original.sourceNames)
            for u in (try? FileManager.default.contentsOfDirectory(at: p.folder, includingPropertiesForKeys: nil)) ?? [] where u.pathExtension == "gcpraw" && !used.contains(u.lastPathComponent) {
                try? FileManager.default.removeItem(at: u)
            }
            for n in used { let r = try AudioRawFile(p.folder.appendingPathComponent(n)); f[n] = r; m[n] = try AudioPeakMap(r) }
            return (f, m)
        }
        sources = files; peaks = maps; project = p; doc = p.doc
        undoStack = []; redoStack = []; selection = nil; player.position = 0
        stamp(); fit(); peaksVersion += 1
    }
    func restart() {
        guard let p = project else { return }
        commit { $0 = p.original }
        selection = nil; resumed = false; fit()
    }
    func dismissResumed() { resumed = false }
    func close() { player.tearDown(); saveNow(); project = nil; sources = [:]; peaks = [:]; selection = nil; refreshRecents() }
    func refreshRecents() {
        Task { recents = await Task.detached { AudioProjectFile.all().filter(\.edited) }.value }
    }
    func deleteProject(_ p: AudioProjectFile) { try? FileManager.default.removeItem(at: p.folder); refreshRecents() }
    func rename(_ n: String) { let n = AudioPaths.safe(n); guard !n.isEmpty else { return }; project?.name = n; scheduleSave() }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { self?.saveNow() }
        }
    }
    func saveNow() {
        saveTask?.cancel()
        guard var p = project else { return }
        p.doc = doc; p.updated = Date(); project = p
        do { try p.save() } catch { library.error = error.localizedDescription }
    }

    // MARK: Desfazer

    private func stamp() { canUndo = !undoStack.isEmpty; canRedo = !redoStack.isEmpty }
    func commit(_ change: (inout AudioEditDoc) -> Void) {
        var d = doc
        change(&d)
        guard d != doc else { return }
        undoStack.append(doc); if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack = []; apply(d)
    }
    private func apply(_ d: AudioEditDoc) {
        let was = player.playing
        player.pause(); doc = d
        if let s = selection { let r = s.clamped(to: 0..<max(0, d.frames)); selection = r.isEmpty ? nil : r }
        player.position = min(player.position, d.frames)
        stamp(); scheduleSave()
        if was { play() }
    }
    func undo() { guard let d = undoStack.popLast() else { return }; redoStack.append(doc); apply(d) }
    func redo() { guard let d = redoStack.popLast() else { return }; undoStack.append(doc); apply(d) }
    /// Ajuste contínuo (deslizante): um só passo de desfazer por gesto.
    func editing(_ on: Bool) {
        if on { gesture = doc } else if let g = gesture { gesture = nil; if g != doc { undoStack.append(g); redoStack = []; stamp(); scheduleSave() } }
    }
    func adjustClip(_ i: Int, _ change: (inout AudioClipItem) -> Void) {
        guard doc.clips.indices.contains(i) else { return }
        if gesture != nil { player.pause(); change(&doc.clips[i]) } else { commit { change(&$0.clips[i]) } }
    }

    // MARK: Transporte

    func play() {
        guard doc.frames > 0 else { return }
        do {
            if let s = selection {
                try player.play(renderer, from: s.contains(player.position) && !loop ? player.position : s.lowerBound, to: s.upperBound, loop: loop ? s : nil)
            } else {
                let p = player.position >= doc.frames - 10 ? 0 : player.position
                try player.play(renderer, from: p, loop: loop ? 0..<doc.frames : nil)
            }
        } catch { library.error = error.localizedDescription }
    }
    func toggle() { player.playing ? player.pause() : play() }
    func seek(_ p: Int) {
        let p = max(0, min(doc.frames, p)), was = player.playing
        player.pause(); player.position = p; reveal(p)
        if was { play() }
    }
    func jump(_ sec: Double) { seek(player.position + Int(sec * rate)) }

    // MARK: Visão

    var fitted: Double { max(0.02, Double(max(1, doc.frames)) / max(50, width)) }
    func fit() { perPoint = fitted; start = 0 }
    func zoom(_ k: Double, anchor x: Double? = nil) {
        let x = x ?? width / 2, at = start + x * perPoint
        perPoint = min(fitted, max(0.05, perPoint / k))
        scroll(to: at - x * perPoint)
    }
    func scroll(to s: Double) { start = max(0, min(max(0, Double(doc.frames) - width * perPoint), s)) }
    func reveal(_ p: Int) {
        let x = (Double(p) - start) / perPoint
        if x < 0 || x > width { scroll(to: Double(p) - width * perPoint * 0.3) }
    }
    func follow(_ p: Int) { let x = (Double(p) - start) / perPoint; if x > width * 0.95 || x < 0 { scroll(to: Double(p) - width * perPoint * 0.1) } }
    func showSelection() { guard let s = selection else { return fit() }; perPoint = min(fitted, Double(s.count) / (width * 0.8)); scroll(to: Double(s.lowerBound) - width * perPoint * 0.1) }
    /// Ímã em divisões, marcadores, regiões e cursor; depois corte limpo no cruzamento por zero.
    func snap(_ p: Int, cursor: Bool = true) -> Int {
        let p = max(0, min(doc.frames, p))
        if magnet {
            var t = doc.joints + doc.markers.map(\.at) + doc.regions.flatMap { [$0.start, $0.end] } + [0, doc.frames]
            if cursor { t.append(player.position) }
            let m = AudioSnap.magnet(p, t, tolerance: Int(10 * perPoint))
            if m != p { return m }
        }
        return clean(p)
    }
    private func clean(_ p: Int) -> Int { snapZero && !doc.joints.contains(p) ? AudioSnap.zero(renderer, p) : p }

    // MARK: Edição

    func split() {
        let points = selection.map { [$0.lowerBound, $0.upperBound] } ?? [clean(player.position)]
        commit { d in for p in points { d.split(at: p) } }
    }
    /// Sem seleção, age no trecho sob o cursor quando há mais de um.
    private func required() -> Range<Int>? {
        if let s = selection { return s }
        Busy.shared.say(L("Selecione um trecho na forma de onda ou clique em um bloco abaixo dela"))
        return nil
    }
    func delete(gap: Bool = false) {
        guard let s = required() else { return }
        guard gap || s.count < doc.frames else { Busy.shared.say(L("Não dá para excluir o áudio inteiro.")); return }
        commit { gap ? $0.silence(s) : $0.remove(s) }
        if !gap { selection = nil; player.position = min(s.lowerBound, doc.frames) }
    }
    func copy() { guard let s = required() else { return }; clipboard = doc.copy(s); clipboardFrames = s.count; Busy.shared.say(L("Copiado")) }
    func cut() { guard let s = required(), s.count < doc.frames else { return }; copy(); delete() }
    func paste() {
        guard !clipboard.isEmpty, clipboard.allSatisfy({ $0.source == nil || sources[$0.source ?? ""] != nil }) else { return }
        let at = selection?.lowerBound ?? player.position, s = selection, clip = clipboard, n = clipboardFrames
        commit { d in if let s { d.remove(s) }; d.insert(clip, at: at) }
        selection = at..<(at + n)
    }
    func crop() { guard let s = required() else { return }; commit { $0.crop(to: s) }; selection = nil; player.position = 0; fit() }
    func insertSilence() { let p = player.position, n = Int(rate); commit { $0.insert([AudioClipItem(source: nil, frames: n)], at: p) } }
    func joinAll() { commit { $0.joinContiguous() } }
    func selectClip(_ i: Int) { guard doc.clips.indices.contains(i) else { return }; selection = doc.range(i) }
    func moveClip(_ i: Int, to j: Int) { commit { $0.move(from: i, to: j) }; if let k = doc.clips.indices.contains(j) ? j : nil { selection = doc.range(k) } }
    func selectAll() { selection = doc.frames > 0 ? 0..<doc.frames : nil }

    func addMarker(_ n: String? = nil) {
        let p = player.position
        commit { d in d.markers.append(AudioMarkItem(at: p, name: n ?? "\(L("Marcador")) \(d.markers.count + 1)")); d.markers.sort { $0.at < $1.at } }
        Busy.shared.say(L("Marcador em {0}", AudioTime.precise(p, rate)))
    }
    func addRegion(_ n: String? = nil) {
        guard let s = required() else { return }
        commit { d in
            let c = AudioRegionItem.colors[d.regions.count % AudioRegionItem.colors.count]
            d.regions.append(AudioRegionItem(start: s.lowerBound, end: s.upperBound, name: n ?? "\(L("Região")) \(d.regions.count + 1)", color: c)); d.regions.sort { $0.start < $1.start }
        }
    }

    // MARK: Efeitos

    func applyFX(_ id: String, _ params: [String: Double]) {
        guard let p = project, let def = AudioFX.def(id) else { return }
        if id == "mono" || id == "stereo" { commit { $0.channels = id == "mono" ? 1 : 2 }; return }
        let r = def.whole ? 0..<doc.frames : target, render = renderer
        Busy.shared.run("Processando o áudio…") { [self] in
            if id == "trimsil" || id == "pauses" {
                let cuts = try await audioDetached { try AudioFX.cuts(id, params) { render.reader(r) } }
                guard !cuts.isEmpty else { Busy.shared.say(L("Nenhum silêncio para cortar.")); return }
                commit { $0.remove(cuts.map { ($0.lowerBound + r.lowerBound)..<($0.upperBound + r.lowerBound) }) }
                selection = nil
                return
            }
            let file = "fx-\(UUID().uuidString.prefix(8)).gcpraw", url = p.folder.appendingPathComponent(file), ch = doc.channels
            let done = try await audioDetached { () -> (AudioRawFile, AudioPeakMap) in
                do {
                    let src = try AudioFX.reader(id, params) { render.reader(r) }
                    let fit: AudioBlockReader = src.channelCount == ch ? src : AudioMixReader(src, channels: ch)
                    try AudioRawWriter.write(fit, to: url) { v in Task { @MainActor in Busy.shared.progress = v } }
                    let f = try AudioRawFile(url)
                    return (f, try AudioPeakMap(f))
                } catch { try? FileManager.default.removeItem(at: url); throw error }
            }
            sources[file] = done.0; peaks[file] = done.1; peaksVersion += 1
            let whole = r.count == doc.frames
            commit { $0.replace(r, source: file, frames: done.0.frames) }
            if selection != nil { selection = whole ? nil : r.lowerBound..<(r.lowerBound + done.0.frames) }
        }
    }
    /// Prévia do efeito nos próximos 8 s da seleção, sem alterar o documento.
    func previewFX(_ id: String, _ params: [String: Double], loop: Bool = false) async throws {
        let t = target, from = t.contains(player.position) && t.upperBound - player.position > Int(rate) ? player.position : t.lowerBound
        let r = from..<min(t.upperBound, from + Int(rate * 8)), render = renderer, d = doc
        let url = try AudioPaths.temp("previa.gcpraw")
        let f = try await audioDetached { () -> AudioRawFile in
            defer { try? FileManager.default.removeItem(at: url) } // o mapeamento em memória continua válido
            let src = try AudioFX.reader(id, params) { render.reader(r) }
            try AudioRawWriter.write(src.channelCount == d.channels ? src : AudioMixReader(src, channels: d.channels), to: url)
            return try AudioRawFile(url)
        }
        try Task.checkCancellation()
        let p = AudioEditDoc(sampleRate: d.sampleRate, channels: d.channels, clips: [AudioClipItem(source: "p", frames: f.frames)])
        let keep = player.position
        try player.play(AudioEditRenderer(doc: p, sources: ["p": f]), from: 0, loop: loop ? 0..<f.frames : nil)
        previewReturn = keep
    }
    private var previewReturn: Int?
    func stopPreview() { player.pause(); if let p = previewReturn { player.position = p; previewReturn = nil } }

    // MARK: Exportar

    func export(_ range: Range<Int>?, format: AudioFileFormat, options: AudioEncodeOptions, name: String) async throws -> URL {
        let render = renderer, r = range ?? 0..<doc.frames
        guard !r.isEmpty else { throw AudioStudioError.empty }
        var tags = AudioTags()
        if options.keepTags, let item { tags = await AudioTags.read(library.file(for: item)) }
        if tags.title == nil || range != nil { tags.title = name }
        let out = try AudioPaths.temp(AudioPaths.safe(name) + "." + format.ext), t = tags
        try await audioDetached { try await AudioEncode.write(render.reader(r), to: out, format: format, options: options, tags: t) { v in Task { @MainActor in Busy.shared.progress = v } } }
        return out
    }
    func save(format: AudioFileFormat, options: AudioEncodeOptions, selectionOnly: Bool) {
        let n = name + (selectionOnly ? " (\(L("Trecho")))" : ""), r = selectionOnly ? selection : nil
        Busy.shared.run("Processando o áudio…") { [self] in
            let u = try await export(r, format: format, options: options, name: n)
            defer { AudioPaths.discard(u) }
            let i = try library.addExport(u, name: u.lastPathComponent, from: item)
            Busy.shared.say(L("Salvo: {0}", i.originalName))
        }
    }
    /// Um arquivo por trecho entre divisões e marcadores.
    func saveParts(format: AudioFileFormat, options: AudioEncodeOptions) {
        let cuts = Array(Set(doc.joints + doc.markers.map(\.at) + [0, doc.frames])).sorted()
        let parts = zip(cuts, cuts.dropFirst()).map { $0..<$1 }.filter { $0.count > Int(rate * 0.05) }
        guard parts.count > 1 else { Busy.shared.say(L("Divida o áudio ou adicione marcadores primeiro.")); return }
        Busy.shared.run("Processando o áudio…") { [self] in
            for (i, r) in parts.enumerated() {
                try Task.checkCancellation()
                let mark = doc.markers.first { $0.at == r.lowerBound }?.name
                let u = try await export(r, format: format, options: options, name: "\(name) \(String(format: "%02d", i + 1))" + (mark.map { " - \($0)" } ?? ""))
                defer { AudioPaths.discard(u) }
                _ = try library.addExport(u, name: u.lastPathComponent, from: item)
            }
            Busy.shared.say(L("Dividido em {0} arquivos", parts.count))
        }
    }
}
