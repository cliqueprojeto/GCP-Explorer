import SwiftUI
import UniformTypeIdentifiers

/// Estúdio de áudio: gravar, editar, áudios do WhatsApp, transcrever e converter.
struct AudioStudioView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case record, edit, whatsapp, transcribe, convert
        var id: Self { self }
        var label: LocalizedStringKey { switch self { case .record: "Gravar"; case .edit: "Editar"; case .whatsapp: "WhatsApp"; case .transcribe: "Transcrever"; case .convert: "Converter" } }
        var icon: String { switch self { case .record: "mic"; case .edit: "waveform.path"; case .whatsapp: "message"; case .transcribe: "text.quote"; case .convert: "arrow.triangle.2.circlepath" } }
    }
    private let item: MediaItem?, url: URL?
    @ObservedObject private var library: MediaLibrary
    @StateObject private var session: AudioStudioSession
    @StateObject private var recorder: AudioRecorderEngine
    @State private var tab: Tab
    @State private var transcript: AudioTranscriptSource?
    @State private var convert: [MediaItem] = []
    @State private var picking: Pick?
    @State private var files: Pick?
    @State private var importing = false
    @State private var opened = false
    @Environment(\.palette) private var palette
    @Environment(\.scenePhase) private var phase
    private enum Pick: Identifiable { case edit, transcribe, convert, whatsapp; var id: Self { self } }

    init(item: MediaItem? = nil, library: MediaLibrary) { self.init(item: item, url: nil, library: library, tab: item == nil ? .record : .edit) }
    init(item: MediaItem?, url: URL?, library: MediaLibrary, tab: Tab) {
        self.item = item; self.url = url; _library = ObservedObject(wrappedValue: library); _tab = State(initialValue: tab)
        _session = StateObject(wrappedValue: AudioStudioSession(library: library)); _recorder = StateObject(wrappedValue: AudioRecorderEngine(library: library))
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Seção", selection: $tab) { ForEach(Tab.allCases) { Label($0.label, systemImage: $0.icon).tag($0) } }.pickerStyle(.segmented).padding(.horizontal, 10).padding(.vertical, 8)
            Group {
                switch tab {
                case .record: AudioRecordTab(r: recorder, edit: edit, transcribe: { transcript = AudioTranscriptSource(url: $0.raw, name: $0.name, key: $0.id.uuidString); tab = .transcribe })
                case .edit: AudioEditorTab(s: session, openFile: { files = .edit; importing = true }, openLibrary: { picking = .edit }) { u in transcript = AudioTranscriptSource(url: u, name: AudioPaths.stem(u.lastPathComponent), key: nil); tab = .transcribe }
                case .whatsapp: AudioWhatsAppTab(library: library, importFiles: { files = .whatsapp; importing = true }, edit: { session.open($0); tab = .edit }, transcribe: script) { convert = $0; tab = .convert }
                case .transcribe: AudioTranscribeTab(source: $transcript, library: library) { picking = .transcribe }
                case .convert: AudioConvertTab(library: library, list: $convert) { picking = .convert }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(palette.background)
        .navigationTitle("Estúdio de áudio").navigationBarTitleDisplayMode(.inline)
        .sheet(item: $picking) { p in
            AudioLibraryPicker(library: library, kinds: [.audio, .video], multiple: p == .convert) { l in
                switch p {
                case .edit, .whatsapp: if let i = l.first { session.open(i) }
                case .transcribe: if let i = l.first { script(i) }
                case .convert: convert += l.filter { i in !convert.contains { $0.id == i.id } }
                }
            }.themed()
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.types, allowsMultipleSelection: true) { r in
            let p = files
            Task {
                do {
                    let done = await library.importFiles(try r.get())
                    if !done.failures.isEmpty { library.error = done.failures.joined(separator: "\n") }
                    if p == .edit, let i = done.items.first(where: { $0.kind != .photo }) { session.open(i) }
                } catch { library.error = error.localizedDescription }
            }
        }
        .onChange(of: tab) { _, _ in session.player.pause() }
        .onChange(of: phase) { _, v in if v != .active { session.saveNow() } }
        .onAppear {
            guard !opened else { return }
            opened = true
            if let item, item.kind != .photo { session.open(item); transcript = source(item); convert = [item] } else if let url { session.open(url: url, name: AudioPaths.stem(url.lastPathComponent)) }
        }
        .onDisappear { session.player.tearDown(); session.saveNow(); if recorder.active { recorder.stop() } }
        .interactiveDismissDisabled(recorder.active)
    }
    static let types: [UTType] = [.audio, .movie] + ["opus", "ogg", "oga", "webm", "mkv", "amr", "flac"].compactMap { UTType(filenameExtension: $0) }
    private func source(_ i: MediaItem) -> AudioTranscriptSource { AudioTranscriptSource(url: library.file(for: i), name: AudioPaths.stem(i.originalName), key: i.id.uuidString) }
    private func script(_ i: MediaItem) { transcript = source(i); tab = .transcribe }
    private func edit(_ t: AudioTake) {
        guard let f = try? AudioRawFile(t.raw) else { return }
        session.open(url: t.raw, name: t.name, markers: t.markers.enumerated().map { AudioMarkItem(at: Int($0.element * f.sampleRate), name: "\(L("Marcador")) \($0.offset + 1)") })
        tab = .edit
    }
}
