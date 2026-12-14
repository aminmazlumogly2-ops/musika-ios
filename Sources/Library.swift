import Foundation
import Combine

final class LibraryStore: ObservableObject {
    @Published var tracks: [Track] = []          // canonical by id (first copy wins)
    @Published var playlists: [Playlist] = []
    @Published var history: [String] = []        // track ids, newest first
    @Published var favorites: Set<String> = []

    private let key = "musika.library.v1"

    init() { load() }

    func track(_ id: String) -> Track? { tracks.first { $0.id == id } }
    func add(_ tracks: [Track]) {
        for t in tracks where self.tracks.first(where: { $0.id == t.id }) == nil {
            self.tracks.append(t)
        }
        save()
    }
    func upsert(_ track: Track) {
        if let i = tracks.firstIndex(where: { $0.id == track.id }) { tracks[i] = track }
        else { tracks.append(track) }
        save()
    }
    func markPlayed(_ id: String) {
        history.removeAll { $0 == id }
        history.insert(id, at: 0)
        history = Array(history.prefix(200))
        save()
    }
    func toggleFavorite(_ id: String) {
        if favorites.contains(id) { favorites.remove(id) } else { favorites.insert(id) }
        save()
    }
    func createPlaylist(name: String) -> Playlist {
        let p = Playlist(name: name)
        playlists.append(p); save(); return p
    }
    func addToPlaylist(_ playlistID: UUID, trackID: String) {
        guard let i = playlists.firstIndex(where: { $0.id == playlistID }),
              !playlists[i].trackIDs.contains(trackID) else { return }
        playlists[i].trackIDs.append(trackID); save()
    }
    func removeFromPlaylist(_ playlistID: UUID, trackID: String) {
        guard let i = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[i].trackIDs.removeAll { $0 == trackID }; save()
    }
    var recentTracks: [Track] { history.compactMap { track($0) } }

    // MARK: - Persistence (UserDefaults JSON; offline files live in Documents)

    private struct Snapshot: Codable {
        var tracks: [Track]; var playlists: [Playlist]; var history: [String]; var favorites: [String]
    }
    private func save() {
        let s = Snapshot(tracks: tracks, playlists: playlists, history: history, favorites: Array(favorites))
        if let data = try? JSONEncoder().encode(s) { UserDefaults.standard.set(data, forKey: key) }
    }
    private func load() {
        guard let data = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        tracks = s.tracks; playlists = s.playlists; history = s.history; favorites = Set(s.favorites)
    }
}
