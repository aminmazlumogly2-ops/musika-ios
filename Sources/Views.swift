import SwiftUI
import UIKit

// MARK: - Artwork

struct ArtworkView: View {
    let url: URL?
    var size: CGFloat = 56
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6 * size / 56)
                .fill(Color.secondary.opacity(0.15))
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "music.note").foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 6 * size / 56))
        .task(id: url?.absoluteString) {
            image = nil
            guard let url else { return }
            if let data = try? await Net.getData(url) { image = UIImage(data: data) }
        }
    }
}

// Dominant colors from artwork (for player background)
struct ArtworkColors: ViewModifier {
    let url: URL?
    @Binding var colors: [Color]
    @State private var loaded = false

    func body(content: Content) -> some View {
        content.task(id: url?.absoluteString) {
            guard let url, !loaded else { return }
            guard let data = try? await Net.getData(url), let img = UIImage(data: data),
                  let avg = img.averageColor() else { return }
            withAnimation(.easeInOut(duration: 0.8)) {
                colors = [Color(uiColor: avg), Color(uiColor: avg.darker(by: 0.45)), Color(uiColor: avg.darker(by: 0.65))]
            }
            loaded = true
        }
    }
}
extension View { func artworkColors(_ url: URL?, _ c: Binding<[Color]>) -> some View { modifier(ArtworkColors(url: url, colors: c)) } }

extension UIImage {
    func averageColor() -> UIColor? {
        guard let cg = cgImage?.cropping(to: CGRect(x: 0, y: 0, width: min(size.width, 40), height: min(size.height, 40))) else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return UIColor(red: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255, blue: CGFloat(px[2]) / 255, alpha: 1)
    }
}
extension UIColor {
    func darker(by f: CGFloat) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        func d(_ v: CGFloat) -> CGFloat { max(0, v * (1 - f)) }
        return UIColor(red: d(r), green: d(g), blue: d(b), alpha: a)
    }
}

func fmtTime(_ t: TimeInterval) -> String {
    guard t.isFinite, t >= 0 else { return "0:00" }
    let s = Int(t)
    return String(format: "%d:%02d", s / 60, s % 60)
}

// MARK: - Track row

struct TrackRow: View {
    let track: Track
    var isCurrent: Bool = false
    var onTap: () -> Void
    var onPlayNext: (() -> Void)? = nil
    var onAddToQueue: (() -> Void)? = nil
    var onDownload: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(url: track.artwork600, size: 52)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(track.title).font(.body).lineLimit(1)
                        .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                    if track.explicit {
                        Text("E").font(.system(size: 10, weight: .bold)).padding(.horizontal, 3).padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.35)).clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                    if track.isDownloaded {
                        Image(systemName: "arrow.down.circle.fill").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(track.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(fmtTime(track.duration)).font(.caption).foregroundStyle(.secondary)
            Menu {
                if let onPlayNext { Button("Играть далее", systemImage: "text.line.first.and.arrowtriangle.forward") { onPlayNext() } }
                if let onAddToQueue { Button("Добавить в очередь", systemImage: "text.append") { onAddToQueue() } }
                if let onDownload { Button("Скачать", systemImage: "arrow.down") { onDownload() } }
            } label: {
                Image(systemName: "ellipsis").foregroundStyle(.secondary).padding(8)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { onTap() }
    }
}

// MARK: - Mini player

struct MiniPlayerView: View {
    @ObservedObject var audio: AudioEngine
    var onOpen: () -> Void

    var body: some View {
        if let t = audio.current {
            HStack(spacing: 12) {
                ArtworkView(url: t.artwork600, size: 48)
                VStack(alignment: .leading, spacing: 1) {
                    Text(t.title).font(.subheadline.weight(.medium)).lineLimit(1)
                    Text(t.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button { audio.togglePlayPause() } label: {
                    Image(systemName: audio.isPlaying ? "pause.fill" : "play.fill").font(.title3)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button { audio.next() } label: {
                    Image(systemName: "forward.fill").font(.title3)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 12).padding(.bottom, 4)
            .shadow(radius: 8, y: 4)
            .onTapGesture { onOpen() }
            .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { v in
                if v.translation.height < -30 { onOpen() }
            })
        }
    }
}

// MARK: - Full player

struct FullPlayerView: View {
    @ObservedObject var audio: AudioEngine
    @Environment(\.dismiss) private var dismiss
    @State private var colors: [Color] = [Color(white: 0.15), Color(white: 0.08), Color(white: 0.04)]
    @State private var showLyrics = false
    @State private var showQueue = false
    @State private var lyrics: [LyricLine] = []
    @State private var plainLyrics: String?
    @State private var scrubbing = false
    @State private var scrubValue = 0.0

    var body: some View {
        ZStack {
            LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .artworkColors(audio.current?.artwork600, $colors)

            VStack(spacing: 0) {
                HStack {
                    Button { dismiss() } label: { Image(systemName: "chevron.down").font(.title3).foregroundStyle(.white) }
                    Spacer()
                    Text(audio.current?.album ?? "").font(.caption).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                    Spacer()
                    Button { showQueue.toggle() } label: { Image(systemName: "list.bullet").font(.title3).foregroundStyle(.white) }
                }
                .padding()

                if showLyrics {
                    LyricsView(lines: lyrics, plain: plainLyrics, currentTime: audio.currentTime)
                        .frame(maxHeight: .infinity)
                } else {
                    ArtworkView(url: audio.current?.artwork600, size: 320)
                        .shadow(radius: 24, y: 12)
                        .scaleEffect(audio.isPlaying ? 1.0 : 0.86)
                        .animation(.easeInOut(duration: 0.35), value: audio.isPlaying)
                        .padding(.vertical, 24)
                        .onTapGesture { loadLyrics() }
                }

                if let t = audio.current {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.title).font(.title2.weight(.bold)).foregroundStyle(.white).lineLimit(1)
                        Text(t.artist).font(.title3).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 28)
                }

                VStack(spacing: 6) {
                    Slider(value: Binding(
                        get: { scrubbing ? scrubValue : audio.currentTime },
                        set: { scrubValue = $0 }
                    ), in: 0...max(audio.duration, 1), onEditingChanged: { editing in
                        scrubbing = editing
                        if !editing { audio.seek(to: scrubValue) }
                    })
                    .accentColor(.white)
                    HStack {
                        Text(fmtTime(scrubbing ? scrubValue : audio.currentTime)).font(.caption2).foregroundStyle(.white.opacity(0.7))
                        Spacer()
                        Text("-" + fmtTime(max(0, audio.duration - audio.currentTime))).font(.caption2).foregroundStyle(.white.opacity(0.7))
                    }
                }
                .padding(.horizontal, 28).padding(.top, 12)

                HStack(spacing: 36) {
                    Button { audio.shuffle.toggle() } label: {
                        Image(systemName: "shuffle").font(.title3)
                            .foregroundStyle(audio.shuffle ? Color.accentColor : .white.opacity(0.7))
                    }
                    Button { audio.previous() } label: { Image(systemName: "backward.fill").font(.largeTitle).foregroundStyle(.white) }
                    Button { audio.togglePlayPause() } label: {
                        Image(systemName: audio.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 64)).foregroundStyle(.white)
                    }
                    Button { audio.next() } label: { Image(systemName: "forward.fill").font(.largeTitle).foregroundStyle(.white) }
                    Button { audio.repeatMode = (audio.repeatMode + 1) % 3 } label: {
                        Image(systemName: audio.repeatMode == 2 ? "repeat.1" : "repeat").font(.title3)
                            .foregroundStyle(audio.repeatMode > 0 ? Color.accentColor : .white.opacity(0.7))
                    }
                }
                .padding(.vertical, 12)

                HStack(spacing: 12) {
                    Image(systemName: "speaker.wave.1.fill").foregroundStyle(.white.opacity(0.7)).font(.caption)
                    Slider(value: Binding(get: { volume }, set: { volume = $0; audio.volume = Float($0) }), in: 0...1).accentColor(.white)
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(.white.opacity(0.7)).font(.caption)
                }
                .padding(.horizontal, 28)

                HStack(spacing: 12) {
                    Button(action: loadLyrics) {
                        Label(showLyrics ? "Обложка" : "Текст", systemImage: "quote.bubble")
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(.ultraThinMaterial).clipShape(Capsule())
                    }
                    Menu {
                        Text("EQ пока недоступен на AVPlayer (нужен AVAudioEngine) — скоро.")
                        ForEach(EQPreset.allCases, id: \.self) { p in
                            Button { audio.eqPreset = p } label: {
                                HStack { Text(p.rawValue); if audio.eqPreset == p { Image(systemName: "checkmark") } }
                            }
                        }
                    } label: {
                        Label("EQ: \(audio.eqPreset.rawValue)", systemImage: "slider.vertical.3")
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(.ultraThinMaterial).clipShape(Capsule())
                    }
                    Button { haptics.enabled.toggle() } label: {
                        Label("Haptics", systemImage: "waveform.path.ecg")
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(.ultraThinMaterial).clipShape(Capsule())
                            .foregroundStyle(haptics.enabled ? Color.accentColor : .white)
                    }
                    Button { presentParty = true } label: {
                        Label("Вечеринка", systemImage: "qrcode")
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(.ultraThinMaterial).clipShape(Capsule())
                    }
                    Button { presentCar = true } label: {
                        Label("Авто", systemImage: "car.fill")
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(.ultraThinMaterial).clipShape(Capsule())
                    }
                }
                .padding(.vertical, 14)
                .padding(.bottom, 20)

                if let err = audio.errorMessage {
                    Text(err).font(.caption).foregroundStyle(.yellow).padding(.bottom, 12)
                }
            }
            .foregroundStyle(.white)
        }
        .sheet(isPresented: $showQueue) {
            QueueView(audio: audio)
        }
        .sheet(isPresented: $presentParty) {
            PartyView(audio: audio)
        }
        .fullScreenCover(isPresented: $presentCar) {
            CarModeView(audio: audio)
        }
        .onAppear { loadLyrics() }
        .onChange(of: audio.current?.id) { _, _ in loadLyrics() }
    }

    @State private var presentParty = false
    @State private var presentCar = false
    @ObservedObject private var haptics = HapticsEngine.shared
    @AppStorage("deviceVolume") private var volume: Double = 0.7

    private func loadLyrics() {
        guard let t = audio.current else { return }
        Task {
            if !showLyrics { showLyrics = true }
            let r = await LyricsAPI.fetch(title: t.title, artist: t.artist, duration: t.duration)
            await MainActor.run {
                lyrics = r?.synced ?? []
                plainLyrics = r?.plain
            }
        }
    }
}

enum LyricsMode: String, CaseIterable { case original = "Оригинал"; case translation = "Перевод"; case transliteration = "Транслит" }

struct LyricsView: View {
    let lines: [LyricLine]
    let plain: String?
    let currentTime: TimeInterval
    @State private var mode: LyricsMode = .original
    @State private var translated: [String] = []

    private var displayLines: [LyricLine] {
        switch mode {
        case .original: return lines
        case .transliteration: return lines.map { LyricLine(time: $0.time, text: LyricsTranslator.transliterate($0.text)) }
        case .translation:
            guard !translated.isEmpty else { return lines }
            return lines.enumerated().map { i, l in LyricLine(time: l.time, text: translated.indices.contains(i) ? translated[i] : l.text) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("Режим текста", selection: $mode) {
                ForEach(LyricsMode.allCases, id: \.self) { m in Text(m.rawValue).tag(m) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 28).padding(.top, 8)
            .onChange(of: mode) { _, m in
                guard m == .translation, translated.isEmpty else { return }
                Task {
                    if let t = await LyricsTranslator.translateLines(lines.map(\.text), target: Locale(identifier: "ru")) {
                        await MainActor.run { translated = t }
                    }
                }
            }
            if !displayLines.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(displayLines) { line in
                                let active = abs(line.time - currentTime) < 2.5 || (line.time <= currentTime && isNext(line))
                                Text(line.text.isEmpty ? "♪" : line.text)
                                    .font(.title3.weight(active ? .bold : .regular))
                                    .foregroundStyle(active ? .white : .white.opacity(0.45))
                                    .id(line.id)
                            }
                        }
                        .padding(.horizontal, 28).padding(.vertical, 20)
                    }
                    .onChange(of: currentTime) { _, t in
                        if let cur = displayLines.last(where: { $0.time <= t + 0.3 }) {
                            withAnimation(.easeInOut(duration: 0.4)) { proxy.scrollTo(cur.id, anchor: .center) }
                        }
                    }
                }
            } else if let plain {
                ScrollView {
                    Text(plain).font(.body).foregroundStyle(.white.opacity(0.9))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 28).padding(.vertical, 20)
                }
            } else {
                VStack { Spacer(); Text("Текст не найден").foregroundStyle(.white.opacity(0.6)); Spacer() }
            }
        }
    }
    private func isNext(_ line: LyricLine) -> Bool {
        guard let i = displayLines.firstIndex(where: { $0.id == line.id }) else { return false }
        let prevTime = i > 0 ? displayLines[i - 1].time : -1
        return line.time >= currentTime && prevTime <= currentTime
    }
}

struct QueueView: View {
    @ObservedObject var audio: AudioEngine
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(audio.queue, id: \.id) { t in
                HStack(spacing: 12) {
                    ArtworkView(url: t.artwork600, size: 44)
                    VStack(alignment: .leading) {
                        Text(t.title).lineLimit(1).fontWeight(t.id == audio.current?.id ? .bold : .regular)
                        Text(t.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if t.id == audio.current?.id { Spacer(); Image(systemName: "speaker.wave.2.fill").foregroundStyle(Color.accentColor) }
                }
                .onTapGesture {
                    if let i = audio.queue.firstIndex(where: { $0.id == t.id }) { audio.playQueue(audio.queue, startAt: i) }
                    dismiss()
                }
            }
            .navigationTitle("Очередь")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Готово") { dismiss() } } }
        }
    }
}
