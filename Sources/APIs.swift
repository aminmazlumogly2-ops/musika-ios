import Foundation

enum Net {
    static var session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 15
        c.timeoutIntervalForResource = 30
        c.requestCachePolicy = .returnCacheDataElseLoad
        c.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15"]
        return URLSession(configuration: c)
    }()

    static func get<T: Decodable>(_ url: URL) async throws -> T {
        var r = URLRequest(url: url)
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await session.data(for: r)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func getData(_ url: URL) async throws -> Data {
        let (data, resp) = try await session.data(from: url)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}

// MARK: - iTunes Search API

private struct ITunesResponse: Decodable {
    let results: [ITunesItem]
}
private struct ITunesItem: Decodable {
    let trackId: Int?
    let trackName: String?
    let artistName: String?
    let collectionName: String?
    let trackTimeMillis: Int?
    let artworkUrl100: String?
    let previewUrl: String?
    let trackExplicitness: String?
    let collectionExplicitness: String?
    let trackCensoredName: String?
}

enum Catalog {
    static func searchSongs(query: String, limit: Int = 40) async throws -> [Track] {
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = [
            URLQueryItem(name: "term", value: query),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "\(limit)"),
        ]
        let r: ITunesResponse = try await Net.get(c.url!)
        return r.results.compactMap { item -> Track? in
            guard let id = item.trackId, let title = item.trackName, let artist = item.artistName else { return nil }
            let explicitFlag = (item.trackExplicitness == "explicit") || (item.collectionExplicitness == "explicit")
            return Track(id: "it:\(id)",
                         title: title, artist: artist,
                         album: item.collectionName,
                         duration: TimeInterval((item.trackTimeMillis ?? 0)) / 1000.0,
                         artworkURL: item.artworkUrl100,
                         explicit: explicitFlag,
                         previewURL: item.previewUrl)
        }
    }

    static func lookupAlbum(collectionID: Int) async throws -> [Track] {
        var c = URLComponents(string: "https://itunes.apple.com/lookup")!
        c.queryItems = [
            URLQueryItem(name: "id", value: "\(collectionID)"),
            URLQueryItem(name: "entity", value: "song"),
        ]
        let r: ITunesResponse = try await Net.get(c.url!)
        return r.results.compactMap { item -> Track? in
            guard let id = item.trackId, let title = item.trackName, let artist = item.artistName else { return nil }
            return Track(id: "it:\(id)", title: title, artist: artist, album: item.collectionName,
                         duration: TimeInterval(item.trackTimeMillis ?? 0) / 1000.0,
                         artworkURL: item.artworkUrl100,
                         explicit: item.trackExplicitness == "explicit",
                         previewURL: item.previewUrl)
        }
    }

    static func chartSongs(limit: Int = 30) async throws -> [Track] {
        // US Top Songs RSS — stable public endpoint
        let url = URL(string: "https://rss.itunes.apple.com/api/v1/us/apple-music/top-songs/\(limit)/explicit.json")!
        struct Feed: Decodable { let results: [Entry] }
        struct Entry: Decodable {
            let id: String; let name: String; let artistName: String; let artworkUrl100: String
            let url: String; let kind: String?
        }
        let r: Feed = try await Net.get(url)
        // Batch lookup by ids: fetches real durations/preview URLs so the
        // resolver's ±3s reference is the true length (not a placeholder).
        let ids = r.results.map(\.id).joined(separator: ",")
        var details: [String: Track] = [:]
        if let matched = try? await trackDetails(ids: ids) {
            for t in matched { details[t.id] = t }
        }
        return r.results.map { e in
            let key = "it:\(e.id)"
            if let d = details[key] { return d }
            // duration 0 = unknown: resolver then scores by title/presence only
            return Track(id: key, title: e.name, artist: e.artistName, album: nil,
                         duration: 0, artworkURL: e.artworkUrl100, explicit: true)
        }
    }

    /// Batch lookup (up to 200 ids per request) for full track metadata.
    static func trackDetails(ids: String) async throws -> [Track] {
        var c = URLComponents(string: "https://itunes.apple.com/lookup")!
        c.queryItems = [URLQueryItem(name: "id", value: ids),
                        URLQueryItem(name: "entity", value: "song")]
        let r: ITunesResponse = try await Net.get(c.url!)
        return r.results.compactMap { item -> Track? in
            guard let id = item.trackId, let title = item.trackName, let artist = item.artistName else { return nil }
            return Track(id: "it:\(id)", title: title, artist: artist, album: item.collectionName,
                         duration: TimeInterval(item.trackTimeMillis ?? 0) / 1000.0,
                         artworkURL: item.artworkUrl100,
                         explicit: item.trackExplicitness == "explicit" || item.collectionExplicitness == "explicit",
                         previewURL: item.previewUrl)
        }
    }
}

// MARK: - LRCLIB lyrics

private struct LRCLIBResponse: Decodable {
    let syncedLyrics: String?
    let plainLyrics: String?
}

enum LyricsAPI {
    static func fetch(title: String, artist: String, duration: TimeInterval) async -> (synced: [LyricLine], plain: String?)? {
        var c = URLComponents(string: "https://lrclib.net/api/get")!
        c.queryItems = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist),
            URLQueryItem(name: "duration", value: "\(Int(duration))"),
        ]
        guard let url = c.url else { return nil }
        var req = URLRequest(url: url)
        req.setValue("MusikaPlayer/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await Net.session.data(for: req),
              let r = try? JSONDecoder().decode(LRCLIBResponse.self, from: data) else { return nil }
        var synced: [LyricLine] = []
        if let s = r.syncedLyrics, !s.isEmpty { synced = parseLRC(s) }
        return (synced, r.plainLyrics)
    }

    private static func parseLRC(_ text: String) -> [LyricLine] {
        var out: [LyricLine] = []
        for raw in text.split(separator: "\n") {
            let line = String(raw)
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { continue }
            let stamp = String(line[line.index(after: line.startIndex)..<close])
            let parts = stamp.split(separator: ":")
            guard parts.count == 2, let mm = Double(parts[0]), var ss = Double(parts[1]) else { continue }
            // steam: "mm:ss.xx" — ss may be "ss.xx"
            let textPart = String(line[line.index(after: close)...]).trimmingCharacters(in: .whitespaces)
            if ss >= 60 { ss = ss.truncatingRemainder(dividingBy: 60) }
            out.append(LyricLine(time: mm * 60 + ss, text: textPart))
        }
        return out.sorted { $0.time < $1.time }
    }
}

// MARK: - Stream resolver (Invidious, multi-instance fallback)

private struct InvSearchItem: Decodable {
    let title: String?
    let videoId: String?
    let author: String?
    let lengthSeconds: Int?
}
private struct InvVideo: Decodable {
    let lengthSeconds: Int?
    let adaptiveFormats: [InvFormat]?
}
private struct InvFormat: Decodable {
    let itag: String?
    let type: String?
    let url: String?
    let bitrate: Int?
}

enum StreamResolver {
    // Verified live (2026-12): yt.chocolatemoo53.com serves real audio/mp4 streams.
    // Order = priority; the app walks the list until one yields a valid stream.
    static let instances = [
        "yt.chocolatemoo53.com",
        "inv.nadeko.net",
        "invidious.nerdvpn.de",
    ]

    private static let bannedWords = ["slowed", "reverb", "nightcore", "karaoke", "instrumental",
                                      "cover", "live", "radio edit", "clean version", "censored"]

    /// Returns (streamURL, videoID) for the given catalog track, or throws.
    static func resolve(track: Track, userQuery: String) async throws -> (String, String) {
        let query = "\(track.artist) \(track.title)"
        let userWantsBanned = bannedWords.contains { userQuery.lowercased().contains($0) }
        let ref = track.refDuration()

        var lastError: Error = URLError(.unknown)
        for host in instances {
            do {
                let candidates = try await search(host: host, query: query)
                let scored = candidates
                    .map { (item: $0, score: score(item, ref: ref, userWantsBanned: userWantsBanned)) }
                    .filter { $0.score != .reject }
                    .sorted { $0.score.rank > $1.score.rank }
                for cand in scored.prefix(3) {
                    guard let vid = cand.item.videoId else { continue }
                    if let url = try? await audioURL(host: host, videoID: vid) {
                        return (url, vid)
                    }
                }
                lastError = URLError(.badServerResponse)
            } catch {
                lastError = error
                continue
            }
        }
        throw lastError
    }

    private enum Score { case reject, low, ok, perfect
        var rank: Int { switch self { case .reject: -1; case .low: 0; case .ok: 1; case .perfect: 2 } }
    }

    private static func score(_ item: InvSearchItem, ref: Int, userWantsBanned: Bool) -> Score {
        guard let len = item.lengthSeconds, len > 0 else { return .low }
        // ref <= 30 means catalog duration unknown: title filter only, no length reject
        let diff = ref > 30 ? abs(len - ref) : 0
        if diff > 3 && ref > 30 { return .reject }           // strict ±3s anti-junk rule
        let t = (item.title ?? "").lowercased()
        if !userWantsBanned, bannedWords.contains(where: { t.contains($0) }) { return .reject }
        if t.contains("clean") || t.contains("censored") { return .reject }
        if diff <= 3 { return .perfect }
        return .ok
    }

    private static func search(host: String, query: String) async throws -> [InvSearchItem] {
        var c = URLComponents(string: "https://\(host)/api/v1/search")!
        c.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "type", value: "video")]
        return try await Net.get(c.url!)
    }

    private static func audioURL(host: String, videoID: String) async throws -> String {
        let url = URL(string: "https://\(host)/api/v1/videos/\(videoID)")!
        let v: InvVideo = try await Net.get(url)
        guard let formats = v.adaptiveFormats else { throw URLError(.badServerResponse) }
        // Prefer itag 140 (audio/mp4 AAC ~128k); fallback any audio/mp4, then webm.
        func pick(_ itag: String) -> String? {
            formats.first { $0.itag == itag && ($0.url?.isEmpty == false) }?.url
        }
        if let u = pick("140") { return u }
        if let u = formats.first(where: { ($0.type ?? "").contains("audio/mp4") })?.url { return u }
        if let u = pick("251") { return u }
        if let u = formats.first(where: { ($0.type ?? "").hasPrefix("audio") })?.url { return u }
        throw URLError(.badServerResponse)
    }
}
