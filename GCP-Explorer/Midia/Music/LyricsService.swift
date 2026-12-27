import SwiftUI

/// Busca automática de letra, uma por vez e sem alertas: rede fora do ar não atrapalha a música.
@MainActor
final class LyricsService: ObservableObject {
    static let shared = LyricsService()
    @Published private(set) var fetching: UUID?
    private var tried = Set<UUID>(), task: Task<Void, Never>?

    func autoFetch(_ item: MediaItem) {
        let store = MusicStore.shared
        guard store.prefs.value.autoLyrics, (store.lyrics.value[item.id] ?? LyricsDoc()).isEmpty else { return }
        if let own = store.info(item.id)?.lyrics, !own.isEmpty {
            store.lyrics.value[item.id] = LyricText.isSynced(own) ? LyricsDoc(synced: own) : LyricsDoc(plain: own)
            return
        }
        let t = store.track(for: item)
        guard t.named, !t.artist.isEmpty, !tried.contains(item.id) else { return }
        task?.cancel()
        task = Task {
            fetching = item.id; defer { if fetching == item.id { fetching = nil } }
            guard let hits = try? await MusicNet.lyrics(t.artist + " " + t.title, song: t.song), !Task.isCancelled else { return }
            tried.insert(item.id)
            guard let h = hits.first(where: { $0.score >= 62 }), (store.lyrics.value[item.id] ?? LyricsDoc()).isEmpty else { return }
            store.lyrics.value[item.id] = LyricsDoc(synced: h.synced, plain: h.plain)
        }
    }
}
