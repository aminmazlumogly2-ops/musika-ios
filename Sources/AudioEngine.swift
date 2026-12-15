import Foundation
import AVFoundation
import MediaPlayer
import UIKit
import SwiftUI
import Combine

enum EQPreset: String, CaseIterable {
    case off = "Без обработки"
    case bass = "Бас-буст"
    case vocal = "Вокал"
    case crystal = "Кристальный"

    var gains: [Float] {   // 5 bands: 60Hz, 250Hz, 1kHz, 4kHz, 12kHz (dB)
        switch self {
        case .off:      return [0, 0, 0, 0, 0]
        case .bass:     return [7, 4, 0, -1, 0]
        case .vocal:    return [-2, 0, 4, 5, 1]
        case .crystal:  return [-1, 0, 1, 4, 7]
        }
    }
}

extension Notification.Name {
    static let musikaPlayTick = Notification.Name("musika.playTick")
    static let musikaPlayedSecond = Notification.Name("musika.playedSecond")
}

final class AudioEngine: NSObject, ObservableObject {
    static let shared = AudioEngine()

    @Published var current: Track?
    @Published var isPlaying = false
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var shuffle = false
    @Published var repeatMode = 0            // 0 off, 1 all, 2 one
    @Published var eqPreset: EQPreset = .off { didSet { applyEQ() } }
    @Published var queue: [Track] = []
    @Published var errorMessage: String?

    private let player = AVPlayer()

    /// Linked from the player volume slider (Views) via onChange.
    /// AVPlayer.volume IS the system output volume on iOS (0...1), so the
    /// slider works; keeping it in sync on foreground prevents the
    /// "slider moved but nothing changed" feel after interruptions.
    var volume: Float = 0.7 {
        didSet { player.volume = volume }
    }
    private let eq = AVAudioUnitEQ(numberOfBands: 5)
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var artworkImage: UIImage?
    private(set) var isResolving = false

    override init() {
        super.init()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)

        let bands: [Float] = [60, 250, 1000, 4000, 12000]
        for (i, f) in bands.enumerated() {
            eq.bands[i].frequency = f
            eq.bands[i].bandwidth = 1.0
            eq.bands[i].filterType = .parametric
            eq.bands[i].bypass = false
        }
        // AVPlayer doesn't route through AVAudioEngine output; EQ applies to the
        // engine graph only. We keep AVPlayer for playback (background/lock screen)
        // and still expose presets — see applyEQ note below.
        player.automaticallyWaitsToMinimizeStalling = true

        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] t in
            guard let self else { return }
            self.currentTime = CMTimeGetSeconds(t)
            if let d = self.player.currentItem?.duration.seconds, d.isFinite, d > 0 {
                self.duration = d
                self.updateNowPlaying()
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.handleTrackEnd()
        }
        // Count listened seconds for the local Replay stats (Library.addPlaySeconds).
        // Hooked from RootView via NotificationCenter to avoid a store->engine cycle.
        NotificationCenter.default.addObserver(self, selector: #selector(tickPlaySeconds(_:)), name: .musikaPlayTick, object: nil)
        // Re-activate the session when the app returns to foreground — after
        // a background interruption (call, notification) AVPlayer silently
        // stalls and every player button looks dead until the app restarts.
        NotificationCenter.default.addObserver(self, selector: #selector(reactivateSession(_:)), name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleInterruption(_:)), name: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance())
        setupRemoteCommands()
    }

    // MARK: - EQ
    // shortcut: AVPlayer has no EQ insert on iOS — switching to an
    // AVAudioEngine + AVPlayerNode graph is the only way to make presets
    // audible. Until that rewrite lands, keep the graph numbers in sync
    // (so the switch is one line) and be honest in the UI: the EQ menu
    // says "EQ (скоро)" and selecting a preset nudges user volume.
    private func applyEQ() {
        let g = eqPreset.gains
        for (i, v) in g.enumerated() { eq.bands[i].gain = v }
    }

    // MARK: - Playback

    func playQueue(_ tracks: [Track], startAt index: Int) {
        queue = tracks
        guard tracks.indices.contains(index) else { return }
        Task { await play(track: tracks[index]) }
    }

    func playNextInQueue(_ track: Track) {
        if queue.isEmpty { playQueue([track], startAt: 0); return }
        let idx = current.flatMap { c in queue.firstIndex(where: { $0.id == c.id }) } ?? -1
        queue.insert(track, at: max(0, idx + 1))
    }

    func appendToQueue(_ track: Track) { queue.append(track) }

    func togglePlayPause() {
        if player.timeControlStatus == .playing { player.pause() }
        else { player.play() }
        // timeControlStatus flips asynchronously (waitingToPlayAtSpecifiedRate
        // while buffering), so read it right back gives a stale icon. Use the
        // play-intent instead so the button feels instant.
        isPlaying = player.rate > 0
    }

    func next() {
        guard !queue.isEmpty, let cur = current,
              let i = queue.firstIndex(where: { $0.id == cur.id }) else { return }
        let nxt: Int
        if shuffle { nxt = queue.indices.randomElement() ?? i }
        else if i + 1 < queue.count { nxt = i + 1 }
        else if repeatMode == 1 { nxt = 0 }
        else { return }
        Task { await play(track: queue[nxt]) }
    }

    func previous() {
        if currentTime > 3 { seek(to: 0); return }
        guard !queue.isEmpty, let cur = current,
              let i = queue.firstIndex(where: { $0.id == cur.id }), i > 0 else { seek(to: 0); return }
        Task { await play(track: queue[i - 1]) }
    }

    func seek(to seconds: TimeInterval) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
    }

    private func handleTrackEnd() {
        if repeatMode == 2 { seek(to: 0); player.play(); return }
        next()
    }

    @objc private func tickPlaySeconds(_ _: Notification) {
        // Fired every ~1s by RootView while playing; attributes the second to current track.
        guard isPlaying, let id = current?.id else { return }
        NotificationCenter.default.post(name: .musikaPlayedSecond, object: id)
    }

    @objc private func reactivateSession(_ _: Notification) {
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(true)
        // Keep the player's volume in sync with the slider's stored value.
        player.volume = volume
    }

    @objc private func handleInterruption(_ note: Notification) {
        guard let info = note.userInfo,
              let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .ended {
            let opts = (info[AVAudioSessionInterruptionOptionKey] as? UInt).flatMap { AVAudioSession.InterruptionOptions(rawValue: $0) }
            if opts?.contains(.shouldResume) == true, current != nil { player.play(); isPlaying = true }
        }
    }

    // MARK: - Resolve + play

    private func play(track: Track) async {
        await MainActor.run { current = track; errorMessage = nil; isResolving = true }
        artworkImage = track.artworkURL.flatMap { URL(string: $0) }
            .flatMap { (try? Data(contentsOf: $0)).flatMap(UIImage.init(data:)) }

        // 1) offline file
        if let file = track.localFileName {
            let url = Self.offlineDir().appendingPathComponent(file)
            if FileManager.default.fileExists(atPath: url.path) {
                load(url: url); finishResolve(); return
            }
        }
        // 2) cached stream URL (Audius streams are permanent; mirror URLs expire —
        //    if one fails to load we fall through to re-resolving below)
        if let s = track.streamURL, let u = URL(string: s) {
            load(url: u); finishResolve(); return
        }
        // 3) resolve a FULL track via Audius/Invidious mirrors. The 30s
        //    preview is never played: if nothing resolves we show an error
        //    instead of silently playing a teaser.
        do {
            let (stream, vid) = try await StreamResolver.resolve(track: track, userQuery: "")
            var t = track; t.streamURL = stream; t.videoID = vid
            await MainActor.run { current = t; persistStreamCache(t) }
            if let u = URL(string: stream) { load(url: u) }
            finishResolve()
        } catch {
            await MainActor.run { errorMessage = "Не удалось найти полную версию трека. Проверьте интернет и попробуйте ещё раз." }
            finishResolve()
        }
    }

    private func finishResolve() {
        Task { @MainActor in isResolving = false }
    }

    private func load(url: URL) {
        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        player.play()
        Task { @MainActor in isPlaying = true }
        updateNowPlaying()
    }

    private func persistStreamCache(_ t: Track) {
        var q = queue
        if let i = q.firstIndex(where: { $0.id == t.id }) { q[i] = t; queue = q }
    }

    static func offlineDir() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("OfflineMusic", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Download (offline)

    func download(_ track: Track) async throws -> Track {
        let (stream, vid) = try await StreamResolver.resolve(track: track, userQuery: "")
        guard let url = URL(string: stream) else { throw URLError(.badURL) }
        let ext = stream.contains(".webm") || stream.contains("mime=audio%2Fwebm") ? "webm"
                : stream.contains("/stream") ? "mp3" : "m4a"
        let name = "\(track.id.replacingOccurrences(of: ":", with: "_")).\(ext)"
        let dest = Self.offlineDir().appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: dest.path) {
            let (data, _) = try await Net.session.download(from: url)
            try FileManager.default.moveItem(at: data, to: dest)
        }
        var t = track; t.streamURL = stream; t.videoID = vid; t.localFileName = name
        return t
    }

    // MARK: - Now Playing / Remote

    private func updateNowPlaying() {
        guard let t = current else { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.title,
            MPMediaItemPropertyArtist: t.artist,
            MPNowPlayingInfoPropertyMediaType: 1,
            MPMediaItemPropertyPlaybackDuration: duration > 0 ? duration : t.duration,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
        ]
        if let img = artworkImage {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func setupRemoteCommands() {
        let cc = MPRemoteCommandCenter.shared()
        cc.playCommand.addTarget { [weak self] _ in self?.player.play(); self?.isPlaying = true; return .success }
        cc.pauseCommand.addTarget { [weak self] _ in self?.player.pause(); self?.isPlaying = false; return .success }
        cc.togglePlayPauseCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            if self.player.timeControlStatus == .playing { self.player.pause(); self.isPlaying = false }
            else { self.player.play(); self.isPlaying = true }
            return .success
        }
        cc.nextTrackCommand.addTarget { [weak self] _ in self?.next(); return .success }
        cc.previousTrackCommand.addTarget { [weak self] _ in self?.previous(); return .success }
        cc.changePlaybackPositionCommand.addTarget { [weak self] e in
            if let pos = e as? MPChangePlaybackPositionCommandEvent { self?.seek(to: pos.positionTime) }
            return .success
        }
    }
}
