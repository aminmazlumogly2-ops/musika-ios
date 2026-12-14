import Foundation

struct Track: Identifiable, Codable, Hashable {
    var id: String               // stable key: iTunes trackId or "yt:<videoId>"
    var title: String
    var artist: String
    var album: String? = nil
    var duration: TimeInterval
    var artworkURL: String? = nil     // URL string, upgraded to 600x600 when needed
    var explicit: Bool = false
    var previewURL: String? = nil     // iTunes 30s preview (fallback only)
    var videoID: String? = nil        // YouTube id when resolved
    var streamURL: String? = nil      // cached direct audio URL (expires, refetched on failure)
    var localFileName: String? = nil  // Documents/OfflineMusic/<file> when downloaded
    var addedAt: Date = Date()

    var isDownloaded: Bool { localFileName != nil }
    var artwork600: URL? {
        guard let s = artworkURL else { return nil }
        return URL(string: s.replacingOccurrences(of: "100x100bb.jpg", with: "600x600bb.jpg"))
    }
    func refDuration() -> Int { Int(duration.rounded()) }
}

struct Playlist: Identifiable, Codable {
    var id: UUID = UUID()
    var name: String
    var trackIDs: [String] = []
    var createdAt: Date = Date()
}

struct LyricLine: Identifiable {
    var id: Int { time1000 }
    var time: TimeInterval
    var text: String
    var time1000: Int { Int(time * 1000) }
}

extension Track {
    /// Local-file import: stable id from file name so reimports dedupe.
    static func imported(fileName: String, title: String, artist: String, duration: TimeInterval) -> Track {
        var t = Track(id: "file:\(fileName)", title: title, artist: artist,
                      duration: duration, localFileName: fileName)
        t.addedAt = Date()
        return t
    }
}
