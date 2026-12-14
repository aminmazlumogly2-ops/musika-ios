import Foundation
import Combine

final class LibraryStore: ObservableObject {
    @Published var tracks: [Track] = []          // canonical by id (first copy wins)
    @Published var playlists: [Playlist] = []
    @Published var history: [String] = []        // track ids, newest first
    @Published var favorites: Set<String> = []
    @Published var banned: Set<String> = []      // "Не предлагать": hidden from recommendations
    @Published var pinnedPlaylists: [UUID] = []  // Pins section order
    @Published var playCounts: [String: Int] = [:]
    @Published var playSeconds: [String: Double] = [:]
    var instances: [String] {
        get { (UserDefaults.standard.stringArray(forKey: "musika.instances") ?? []).filter { !$0.isEmpty } }
        set { UserDefaults.standard.set(newValue, forKey: "musika.instances") }
    }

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
        playCounts[id, default: 0] += 1
        save()
    }
    func addPlaySeconds(_ id: String, _ seconds: Double) {
        playSeconds[id, default: 0] += seconds
        save()
    }
    func toggleBan(_ id: String) {
        if banned.contains(id) { banned.remove(id) } else { banned.insert(id) }
        save()
    }
    func togglePin(_ id: UUID) {
        if pinnedPlaylists.contains(id) { pinnedPlaylists.removeAll { $0 == id } }
        else { pinnedPlaylists.append(id) }
        save()
    }
    /// Tracks the taste engine should play: recent + frequently played, minus banned.
    var tasteTracks: [Track] {
        var out: [Track] = []
        var seen = Set<String>()
        for id in history where !banned.contains(id) && seen.insert(id).inserted {
            if let t = track(id) { out.append(t) }
        }
        let byPlays = playCounts.sorted { $0.value > $1.value }.map(\.key)
        for id in byPlays where !banned.contains(id) && seen.insert(id).inserted {
            if let t = track(id) { out.append(t) }
        }
        return out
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
        var banned: [String] = []
        var pinnedPlaylists: [UUID] = []
        var playCounts: [String: Int] = [:]
        var playSeconds: [String: Double] = [:]
    }
    func saveSnapshot() { save() }
    private func save() {
        let s = Snapshot(tracks: tracks, playlists: playlists, history: history,
                         favorites: Array(favorites), banned: Array(banned),
                         pinnedPlaylists: pinnedPlaylists, playCounts: playCounts, playSeconds: playSeconds)
        if let data = try? JSONEncoder().encode(s) { UserDefaults.standard.set(data, forKey: key) }
    }
    private func load() {
        guard let data = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        tracks = s.tracks; playlists = s.playlists; history = s.history; favorites = Set(s.favorites)
        banned = Set(s.banned); pinnedPlaylists = s.pinnedPlaylists
        playCounts = s.playCounts; playSeconds = s.playSeconds
    }
}
