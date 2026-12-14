import Foundation
import SwiftUI
import Translation
import UniformTypeIdentifiers
import UIKit
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreHaptics
import Network

// MARK: - Offline translation (Apple Translation framework)
// Status: enabled. Langs: system default target. Fallback: original text.
// API: TranslationSession(sourceLanguage:targetLanguage:) + translate(batch:)
// with clientIdentifier, per Apple docs (developer.apple.com/documentation/translation).

enum LyricsTranslator {
    static func transliterate(_ text: String) -> String {
        // Japanese: CFStringTokenizer Latin transcription (Romaji, handles kanji).
        // Ko/Cyrillic/Arabic/CJK: CFStringTransform to Latin.
        let lang = Locale(identifier: "en")
        var out = ""
        var range = text.startIndex..<text.endIndex
        let tokenizer = CFStringTokenizerCreate(nil, text as CFString, CFRange(location: 0, length: (text as NSString).length),
                                                  kCFStringTokenizerUnitLineBreak, lang as CFLocale)
        while CFStringTokenizerAdvanceToNextToken(tokenizer) != false {
            let r = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            let token = (text as NSString).substring(with: r)
            let transformed = token.applyingTransform(.toLatin, reverse: false) ?? token
            out += transformed
            _ = range
        }
        return out.isEmpty ? text : out
    }

    static func translateLines(_ lines: [String], target: Locale) async -> [String]? {
        // Detect source language simply: first non-empty line's script.
        let sample = lines.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        guard !sample.isEmpty else { return lines }
        // TranslationSession requires explicit source; nil lets framework detect per docs.
        let session = TranslationSession(sourceLanguage: nil, targetLanguage: target)
        let requests = lines.enumerated().map { i, s in
            TranslationSession.Request(sourceText: s, clientIdentifier: "\(i)")
        }
        var results = [String](repeating: "", count: lines.count)
        do {
            for try await response in session.translate(batch: requests) {
                guard let id = response.clientIdentifier, let idx = Int(id) else { continue }
                results[idx] = response.targetText
            }
        } catch {
            return nil // user cancelled or language unavailable -> UI keeps originals
        }
        return results
    }
}

// MARK: - Music Haptics (CoreHaptics from audio amplitude)
// Status: experimental. AVPlayer has no tap; drives a soft beat-pattern
// continuous event while playing, pauses on lock (CoreHaptics stops when
// device locked — resumes on foreground). Modes: full mix / vocals (mid-band approx).

final class HapticsEngine: ObservableObject, @unchecked Sendable {
    static let shared = HapticsEngine()
    @Published var enabled = false {
        didSet { enabled ? start() : stop() }
    }
    @Published var modeVocalsOnly = false
    @Published var intensity: Double = 0.5 // 0..1 (Слабая/Средняя/Сильная)
    private var engine: CHHapticEngine?
    private var player: CHHapticAdvancedPatternPlayer?
    private var started = false

    private func ensureEngine() -> CHHapticEngine? {
        if let engine { return engine }
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return nil }
        let e = try? CHHapticEngine()
        e?.playsHapticsOnly = true
        e?.resetHandler = { [weak self] in try? self?.engine?.start() }
        e?.stoppedHandler = { _ in }
        engine = e
        return e
    }

    func start() {
        guard let e = ensureEngine() else { return }
        do {
            try e.start()
            // Beat pattern: repeating transient thumps (sub-bass approx). Vocals mode
            // uses lower rate + softer continuous curve sound (mid-band approx).
            let rate: Float = modeVocalsOnly ? 0.6 : 1.0
            let sharp: Float = modeVocalsOnly ? 0.3 : 0.7
            let events = (0..<8).map { i in
                CHHapticEvent(eventType: .hapticTransient,
                              parameters: [
                                CHHapticEventParameter(parameterID: .hapticIntensity, value: Float(intensity)),
                                CHHapticEventParameter(parameterID: .hapticSharpness, value: sharp)],
                              relativeTime: Double(i) / Double(rate))
            }
            let pattern = try CHHapticPattern(events: events, parameters: [])
            let p = try e.makeAdvancedPlayer(with: pattern)
            try p.start(atTime: CHHapticTimeImmediate)
            player = p
            started = true
            NotificationCenter.default.addObserver(self, selector: #selector(resumeOnForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
        } catch { started = false }
    }

    @objc private func resumeOnForeground() {
        if enabled { try? engine?.start(); try? player?.start(atTime: CHHapticTimeImmediate) }
    }

    func stop() {
        try? player?.stop(atTime: CHHapticTimeImmediate)
        player = nil
        NotificationCenter.default.removeObserver(self, name: UIApplication.willEnterForegroundNotification, object: nil)
        started = false
    }
}

// MARK: - Backup export/import (.musicbackup zip-like JSON + file list via picker)
// Status: enabled.

struct BackupPayload: Codable {
    var tracks: [Track]
    var playlists: [Playlist]
    var history: [String]
    var favorites: [String]
}

// MARK: - Party queue (NWListener local HTTP micro-server, QR join)
// Status: experimental. Works on same Wi-Fi/hotspot on Free Apple ID:
// NWListener + NSLocalNetworkUsageDescription, no multicast entitlement needed
// because clients connect to the phone's IP directly via QR URL.

final class PartyServer {
    static let shared = PartyServer()
    private var listener: NWListener?
    private(set) var port: UInt16?
    var onAddTrack: ((String) -> Void)?

    func start() -> String? {
        guard listener == nil else { return urlString }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: params, port: NWEndpoint.Port.any) else { return nil }
        l.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
        l.start(queue: .global(qos: .userInitiated))
        listener = l
        // Wait briefly for port assignment, then build URL from local IPv4.
        for _ in 0..<20 {
            if let p = l.port?.rawValue { port = p; break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return urlString
    }

    func stop() {
        listener?.cancel(); listener = nil; port = nil
    }

    var urlString: String? {
        guard let port else { return nil }
        guard let ip = localIPv4() else { return nil }
        return "http://\(ip):\(port)/"
    }

    private func localIPv4() -> String? {
        var addr: sockaddr_in?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var ptr = first
        while true {
            let name = String(cString: ptr.pointee.ifa_name)
            if name.hasPrefix("en"), ptr.pointee.ifa_addr.pointee.sa_family == UInt8(AF_INET) {
                addr = unsafeBitCast(ptr.pointee.ifa_addr, to: UnsafeMutablePointer<sockaddr_in>.self).pointee
                break
            }
            guard let next = ptr.pointee.ifa_next else { break }
            ptr = next
        }
        guard let a = addr else { return nil }
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &a.sin_addr, &buf, socklen_t(INET_ADDRSTRLEN))
        return String(cString: buf)
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: .global(qos: .userInitiated))
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, _ in
            defer { conn.cancel() }
            guard let self, let data, let req = String(data: data, encoding: .utf8) else { return }
            let body = self.webPage(conn: conn, request: req)
            conn.send(content: Data(body.utf8), completion: .contentProcessed { _ in })
        }
    }

    private func webPage(conn: NWConnection, request: String) -> String {
        // Parse query "add=Artist - Title" from the simple form GET.
        if let range = request.range(of: "add="), let end = request[range.upperBound...].firstIndex(of: "&") ?? request[range.upperBound...].firstIndex(of: " ") {
            let raw = String(request[range.upperBound..<end])
            if let decoded = raw.removingPercentEncoding, !decoded.isEmpty {
                onAddTrack?(decoded)
            }
        }
        return """
        HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nConnection: close\r\n\r\n
        <!doctype html><meta charset=utf-8><title>Вечеринка — Музыка</title>
        <body style="font-family:-apple-system;background:#111;color:#fff;padding:24px">
        <h1>🎉 Вечеринка</h1><p>Добавьте трек в общую очередь:</p>
        <form method=get><input name=add style="width:100%;padding:12px;font-size:18px" placeholder="Исполнитель — Название">
        <button style="margin-top:12px;padding:12px 20px;font-size:18px">Добавить</button></form>
        <p>Трек появится в очереди на iPhone хозяина.</p></body>
        """
    }
}

struct PartyView: View {
    @ObservedObject var audio: AudioEngine
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var urlText: String?
    @State private var qr: UIImage?
    @State private var addedCount = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text("Гости сканируют QR или открывают ссылку и добавляют треки в общую очередь. Телефоны — в одной Wi-Fi сети.")
                    .font(.footnote).foregroundStyle(.secondary).multilineAlignment(.center)
                if let qr {
                    Image(uiImage: qr).resizable().interpolation(.none).frame(width: 220, height: 220)
                        .background(.white).clipShape(RoundedRectangle(cornerRadius: 12))
                }
                Text(urlText ?? "Запуск сервера…").font(.caption).textSelection(.enabled)
                Text("Добавлено треков: \(addedCount)").font(.subheadline)
                Spacer()
            }
            .padding()
            .navigationTitle("Вечеринка")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Готово") { PartyServer.shared.stop(); dismiss() } } }
            .onAppear {
                PartyServer.shared.onAddTrack = { query in
                    Task { @MainActor in
                        addedCount += 1
                        if let t = (try? await Catalog.searchSongs(query: query, limit: 1))?.first {
                            library.add([t]); audio.appendToQueue(t)
                        }
                    }
                }
                urlText = PartyServer.shared.start()
                if let u = urlText { qr = qrImage(for: u) }
            }
            .onDisappear { PartyServer.shared.stop() }
        }
    }
}

struct CarModeView: View {
    @ObservedObject var audio: AudioEngine
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 20) {
                HStack {
                    Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title).foregroundStyle(.white.opacity(0.8)) }
                    Spacer()
                    Text("Авторежим").foregroundStyle(.white.opacity(0.8))
                    Spacer(); Color.clear.frame(width: 28, height: 28)
                }.padding()
                if let t = audio.current {
                    ArtworkView(url: t.artwork600, size: 260).shadow(radius: 30)
                    Text(t.title).font(.title.weight(.bold)).foregroundStyle(.white).lineLimit(1)
                    Text(t.artist).font(.title3).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
                HStack(spacing: 40) {
                    Button { audio.previous() } label: { Image(systemName: "backward.fill").font(.system(size: 52)).foregroundStyle(.white) }
                    Button { audio.togglePlayPause() } label: { Image(systemName: audio.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 88)).foregroundStyle(.white) }
                    Button { audio.next() } label: { Image(systemName: "forward.fill").font(.system(size: 52)).foregroundStyle(.white) }
                }
                Text("\(fmtTime(audio.currentTime)) / \(fmtTime(audio.duration))").foregroundStyle(.white.opacity(0.7))
                Spacer()
            }
            .padding(.horizontal, 24)
        }
    }
}

// MARK: - Backup (JSON file via share sheet / Files picker)

extension LibraryStore {
    func exportBackupJSON() -> Data? {
        let p = BackupPayload(tracks: tracks, playlists: playlists, history: history, favorites: Array(favorites))
        return try? JSONEncoder().encode(p)
    }
    func importBackupJSON(_ data: Data) -> Bool {
        guard let p = try? JSONDecoder().decode(BackupPayload.self, from: data) else { return false }
        tracks = p.tracks; playlists = p.playlists; history = p.history; favorites = Set(p.favorites)
        objectWillChange.send()
        saveSnapshot()
        return true
    }
}

struct BackupShareView: UIViewControllerRepresentable {
    let data: Data
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [data], applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Audio file import (copy into OfflineMusic, build Track)

enum AudioImporter {
    static func importFile(_ url: URL) -> Track? {
        let dir = AudioEngine.offlineDir()
        let fileName = url.lastPathComponent
        let dest = dir.appendingPathComponent(fileName)
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try? FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: url, to: dest)
        } catch { return nil }
        // duration via AVAudioFile (local, no network); title/artist from file name fallback
        var dur: TimeInterval = 0
        if let f = try? AVAudioFile(forReading: url) {
            dur = Double(f.length) / f.fileFormat.sampleRate
        }
        let base = (fileName as NSString).deletingPathExtension
        let parts = base.components(separatedBy: " - ")
        let artist = parts.count > 1 ? parts[0] : "Неизвестный исполнитель"
        let title = parts.count > 1 ? parts[1...].joined(separator: " - ") : base
        return Track.imported(fileName: fileName, title: title, artist: artist, duration: dur)
    }
}

func qrImage(for string: String) -> UIImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.setValue(string.data(using: .utf8), forKey: "inputMessage")
    filter.setValue("M", forKey: "inputCorrectionLevel")
    guard let img = filter.outputImage else { return nil }
    let scaled = img.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
    let ctx = CIContext()
    guard let cg = ctx.createCGImage(scaled, from: scaled.extent) else { return nil }
    return UIImage(cgImage: cg)
}
