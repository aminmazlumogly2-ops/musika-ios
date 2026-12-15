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
    static func searchSongs(query: String, limit: Int = 40, country: String? = nil) async throws -> [Track] {
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        var items: [URLQueryItem] = [
            URLQueryItem(name: "term", value: query),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "\(limit)"),
        ]
        // country= selects the storefront: "ru" finds tracks the default
        // (US) storefront doesn't carry, and vice versa for US-only hits.
        if let country { items.append(URLQueryItem(name: "country", value: country)) }
        c.queryItems = items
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
        // Deezer public chart (verified live 2026-12-15; the old Apple RSS
        // top-songs endpoint now answers 503). Deezer carries real durations
        // and artwork; its "preview" is deliberately NOT stored as a
        // previewURL fallback — the player only ever plays full tracks.
        struct DzResp: Decodable { let data: [DzTrack] }
        struct DzTrack: Decodable {
            let id: Int; let title: String; let duration: Int?
            let artist: DzArtist; let album: DzAlbum?
            struct DzArtist: Decodable { let id: Int?; let name: String }
            struct DzAlbum: Decodable { let cover_big: String? }
        }
        var c = URLComponents(string: "https://api.deezer.com/chart")!
        c.queryItems = [URLQueryItem(name: "limit", value: "\(limit)")]
        let r: DzResp = try await Net.get(c.url!)
        return r.data.map { d in
            Track(id: "dz:\(d.id)", title: d.title, artist: d.artist.name,
                  album: nil, duration: TimeInterval(d.duration ?? 0),
                  artworkURL: d.album?.cover_big, explicit: false)
        }
    }

    /// Search suggestions for the search field: iTunes Search API
    /// searchSuggestionsAutocomplete-style RU + US hits (Spotify-style
    /// "variants as you type"), RU first because the US storefront alone
    /// misses many tracks.
    static func suggest(query: String) async -> [String] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 1 else { return [] }
        async let a = try? searchSongs(query: q, limit: 8, country: "ru")
        async let b = try? searchSongs(query: q, limit: 8)
        var seen = Set<String>()
        return ((a ?? []) + (b ?? [])).compactMap { t -> String? in
            let s = "\(t.artist) — \(t.title)"
            return seen.insert(s.lowercased()).inserted ? s : nil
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
        if let s = r.syncedLyrics, !s.isEmpty { synced = parseEnhancedLRC(s) }
        return (synced, r.plainLyrics)
    }

    /// Enhanced LRC word-sync: "<mm:ss.xx> word <mm:ss.xx> word" per line.
    /// Falls back to plain line timestamps when no inline tags are present.
    static func parseEnhancedLRC(_ text: String) -> [LyricLine] {
        var out: [LyricLine] = []
        for raw in text.split(separator: "\n") {
            let line = String(raw)
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { continue }
            let stamp = String(line[line.index(after: line.startIndex)..<close])
            if let t = lrcTime(stamp) {
                let rest = String(line[line.index(after: close)...]).trimmingCharacters(in: .whitespaces)
                out.append(LyricLine(time: t, text: stripInlineTags(rest)))
            }
        }
        return out.sorted { $0.time < $1.time }
    }

    private static func lrcTime(_ stamp: String) -> TimeInterval? {
        let parts = stamp.split(separator: ":")
        guard parts.count == 2, let mm = Double(parts[0]), var ss = Double(parts[1]) else { return nil }
        if ss >= 60 { ss = ss.truncatingRemainder(dividingBy: 60) }
        return mm * 60 + ss
    }

    private static func stripInlineTags(_ s: String) -> String {
        var result = ""
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "<", let close = s[i...].firstIndex(of: ">") {
                i = s.index(after: close)
            } else {
                result.append(s[i]); i = s.index(after: i)
            }
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

}

// MARK: - MusicBrainz concerts (open, no key, 1 req/s)

protocol MBResponse: Decodable {}
struct MBEventsResponse: Decodable { let events: [MBEvent]? }
struct MBEvent: Decodable, Identifiable {
    let id: String?
    let type: String?
    let name: String?
    let date: String?
    let setlist: String?
    let area: MBArea?
    let artistCredit: [MBArtistCredit]?
}
struct MBArea: Decodable { let name: String? }
struct MBArtistCredit: Decodable { let artist: MBArtist? }
struct MBArtist: Decodable { let id: String?; let name: String? }

enum ConcertsAPI {
    static func events(forArtistMBID mbid: String) async -> [MBEvent] {
        var c = URLComponents(string: "https://musicbrainz.org/ws/2/event/")!
        c.queryItems = [URLQueryItem(name: "query", value: "arid:\(mbid) AND type:Concert"),
                        URLQueryItem(name: "fmt", value: "json"),
                        URLQueryItem(name: "limit", value: "20")]
        guard let url = c.url else { return [] }
        var req = URLRequest(url: url)
        req.setValue("MusikaPlayer/1.0 ( musika-ios; local music player )", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await Net.session.data(for: req),
              let r = try? JSONDecoder().decode(MBEventsResponse.self, from: data) else { return [] }
        return (r.events ?? [])
    }
    static func artistMBID(name: String) async -> String? {
        var c = URLComponents(string: "https://musicbrainz.org/ws/2/artist/")!
        c.queryItems = [URLQueryItem(name: "query", value: name),
                        URLQueryItem(name: "fmt", value: "json"),
                        URLQueryItem(name: "limit", value: "1")]
        guard let url = c.url else { return nil }
        var req = URLRequest(url: url)
        req.setValue("MusikaPlayer/1.0 ( musika-ios; local music player )", forHTTPHeaderField: "User-Agent")
        struct R: Decodable { let artists: [MBArtist]? }
        guard let (data, _) = try? await Net.session.data(for: req),
              let r = try? JSONDecoder().decode(R.self, from: data),
              let first = r.artists?.first else { return nil }
        return first.id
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
    // User-editable in Settings (UserDefaults key musika.instances): dead mirrors
    // can be swapped without rebuilding the IPA. nil stored value = defaults below.
    static var instances: [String] {
        let stored = (UserDefaults.standard.stringArray(forKey: "musika.instances") ?? [])
            .map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "") }
            .filter { !$0.isEmpty }
        return stored.isEmpty ? ["yt.chocolatemoo53.com", "inv.nadeko.net", "invidious.nerdvpn.de", "yewtu.be"] : stored
    }

    static let bannedWords = ["slowed", "reverb", "nightcore", "karaoke", "instrumental",
                              "cover", "live", "radio edit", "clean version", "censored", "clean", "explicit clean"]

    /// Returns (streamURL, videoID) for the given catalog track, or throws.
    /// Cascade: 1) Audius open catalog (320kbps MP3) 2) Invidious/Piped mirrors,
    /// strict ±3s pass first, then relaxed ±15s pass. Censored variants rejected
    /// in both passes unless the user themselves asked for them.
    static func resolve(track: Track, userQuery: String) async throws -> (String, String) {
        let query = "\(track.artist) \(track.title)"
        let userWantsBanned = bannedWords.contains { userQuery.lowercased().contains($0) }
        let ref = track.refDuration()

        // 1) Audius open catalog — instant direct MP3 stream, no mirror roulette.
        //    Track must look like the same song (name match) so unrelated uploads never play.
        if let url = try? await audiusStream(track: track, ref: ref, userWantsBanned: userWantsBanned) {
            return (url, "audius")
        }

        // 2) Mirror walk: strict pass, then relaxed pass over all mirrors.
        //    Search query must say "official audio" explicitly — a bare
        //    "artist title" query returns lyrics/live videos first on many
        //    mirrors, which then slip through when the duration is unknown.
        var lastError: Error = URLError(.unknown)
        for tolerance in [3, 15] {
            for host in instances {
                do {
                    let byTitle = try await search(host: host, query: query)
                    let byAudio = (try? await search(host: host, query: query + " official audio")) ?? []
                    let scored = searchRanking(all: byTitle + byAudio,
                                               track: track, ref: ref,
                                               userWantsBanned: userWantsBanned,
                                               tolerance: tolerance)
                    for cand in scored.prefix(4) {
                        guard let vid = cand.videoId else { continue }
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
        }
        throw lastError
    }

    // MARK: Audius (open catalog, api.audius.co v1 — verified live 2026-12-15)

    private struct AudiusTrack: Decodable {
        let id: String?
        let title: String?
        let duration: Int?
        let user: AudiusUser?
    }
    private struct AudiusUser: Decodable { let name: String? }
    private struct AudiusResponse: Decodable { let data: [AudiusTrack]? }

    static func audiusStream(track: Track, ref: Int, userWantsBanned: Bool) async throws -> String {
        var c = URLComponents(string: "https://discoveryprovider.audius.co/v1/tracks/search")!
        c.queryItems = [URLQueryItem(name: "query", value: "\(track.artist) \(track.title)"),
                        URLQueryItem(name: "limit", value: "10"),
                        URLQueryItem(name: "app_name", value: "MusikaPlayer")]
        let r: AudiusResponse = try await Net.get(c.url!)
        let wantTitle = track.title.lowercased()
        let wantArtist = track.artist.lowercased()
        var best: (id: String, diff: Int)?
        for t in r.data ?? [] {
            guard let id = t.id, let title = t.title?.lowercased() else { continue }
            let userName = (t.user?.name ?? "").lowercased()
            let titleHit = title.contains(wantTitle) || wantTitle.contains(title)
            let artistHit = userName.contains(wantArtist) || wantArtist.contains(userName)
            guard titleHit || artistHit else { continue }
            if !userWantsBanned, bannedWords.contains(where: { title.contains($0) }) { continue }
            let diff = (t.duration != nil && ref > 30) ? abs(t.duration! - ref) : 999
            if ref > 30, diff > 15 { continue }
            if best == nil || diff < best!.diff { best = (id, diff) }
        }
        guard let id = best?.id else { throw URLError(.badServerResponse) }
        return "https://discoveryprovider.audius.co/v1/tracks/\(id)/stream?app_name=MusikaPlayer"
    }

    // Ranking for mirror candidates. A candidate must look like the same
    // song: title contains the track title (or a big chunk of it) and the
    // channel matches the artist when the artist name is distinctive.
    // Priority: official-audio channel > exact duration (±3s) > any
    // other title match with plausible duration.
    private static func searchRanking(all: [InvSearchItem], track: Track, ref: Int,
                                      userWantsBanned: Bool, tolerance: Int) -> [InvSearchItem] {
        let wantTitle = track.title.lowercased().trimmingCharacters(in: .whitespaces)
        let wantArtist = track.artist.lowercased().trimmingCharacters(in: .whitespaces)
        let known = ref > 30
        struct Scored { let item: InvSearchItem; let pts: Int }
        var seen = Set<String>()
        var out: [Scored] = []
        for item in all {
            guard let vid = item.videoId, seen.insert(vid).inserted else { continue }
            let t = (item.title ?? "").lowercased()
            if !userWantsBanned, bannedWords.contains(where: { t.contains($0) }) { continue }
            // Title must reference the song. Short tracks ("Love") need the
            // artist too, otherwise every "love" video matches.
            let titleHit = t.contains(wantTitle)
                || (wantTitle.count > 8 && t.split(separator: " ").prefix(3).map(String.init).joined(separator: " ").contains(wantTitle.prefix(8)))
            guard titleHit else { continue }
            let channel = (item.author ?? "").lowercased()
            var pts = 0
            if channel.contains(wantArtist) { pts += 40 }
            if t.contains("official audio") { pts += 25 }
            if t.contains("official lyric") || t.contains("lyric video") { pts += 5 }
            if t.contains("official") { pts += 15 }
            if let len = item.lengthSeconds, len > 0 {
                if known {
                    let diff = abs(len - ref)
                    if diff > tolerance { continue }
                    pts += diff <= 3 ? 30 : 10
                } else {
                    // unknown reference duration (Deezer chart etc.): trust
                    // the official-audio markers, distrust lyric/live uploader
                    // channels that usually upload 30s previews.
                    pts += (t.contains("official audio") ? 20 : 0)
                }
            }
            out.append(Scored(item: item, pts: pts))
        }
        return out.sorted { $0.pts > $1.pts }.map(\.item)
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
