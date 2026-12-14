import SwiftUI
import UIKit

@main
struct MusikaApp: App {
    @StateObject private var audio = AudioEngine.shared
    @StateObject private var library = LibraryStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(audio)
                .environmentObject(library)
                .tint(Color(red: 0.98, green: 0.16, blue: 0.31)) // #FA233B-ish Apple Music pink
        }
    }
}

// MARK: - Root tabs + mini player

struct RootView: View {
    @EnvironmentObject var audio: AudioEngine
    @State private var showPlayer = false

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView {
                LibraryView()
                    .tabItem { Label("Медиатека", systemImage: "music.note.list") }
                BrowseView()
                    .tabItem { Label("Обзор", systemImage: "play.square.stack") }
                SearchView()
                    .tabItem { Label("Поиск", systemImage: "magnifyingglass") }
            }

            MiniPlayerView(audio: audio) { showPlayer = true }
                .padding(.bottom, 52) // float above tab bar
        }
        .sheet(isPresented: $showPlayer) {
            FullPlayerView(audio: audio)
        }
        .onChange(of: audio.current?.id) { _, newID in
            if let id = newID { libraryMarkPlayed(id) }
        }
    }
    @EnvironmentObject private var library: LibraryStore
    private func libraryMarkPlayed(_ id: String) { library.markPlayed(id) }
}

// MARK: - Library

struct LibraryView: View {
    @EnvironmentObject var audio: AudioEngine
    @EnvironmentObject var library: LibraryStore
    @State private var newPlaylistName = ""
    @State private var showNew = false
    @State private var importText = ""
    @State private var showImport = false

    var body: some View {
        NavigationStack {
            List {
                Section("Плейлисты") {
                    ForEach(library.playlists) { p in
                        NavigationLink(p.name) {
                            PlaylistDetailView(playlistID: p.id)
                        }
                    }
                    Button { showNew = true } label: {
                        Label("Новый плейлист", systemImage: "plus.circle.fill")
                    }
                    Button { showImport = true } label: {
                        Label("Импорт по ссылке", systemImage: "link")
                    }
                }
                if !library.recentTracks.isEmpty {
                    Section("Недавно добавленные") {
                        ForEach(Array(library.recentTracks.prefix(10))) { t in
                            TrackRow(track: t, isCurrent: t.id == audio.current?.id,
                                     onTap: { playFromLibrary(t) })
                        }
                    }
                }
                Section("Скачанные") {
                    let downloaded = library.tracks.filter { $0.isDownloaded }
                    if downloaded.isEmpty {
                        Text("Пока нет офлайн-треков").foregroundStyle(.secondary)
                    } else {
                        ForEach(downloaded) { t in
                            TrackRow(track: t, isCurrent: t.id == audio.current?.id,
                                     onTap: { playFromLibrary(t) })
                        }
                    }
                }
            }
            .navigationTitle("Медиатека")
            .alert("Новый плейлист", isPresented: $showNew) {
                TextField("Название", text: $newPlaylistName)
                Button("Отмена", role: .cancel) {}
                Button("Создать") {
                    if !newPlaylistName.isEmpty { _ = library.createPlaylist(name: newPlaylistName) }
                    newPlaylistName = ""
                }
            }
            .alert("Вставить ссылку на плейлист", isPresented: $showImport) {
                TextField("https://…", text: $importText)
                Button("Отмена", role: .cancel) {}
                Button("Импорт") { importPlaylist() }
            }
        }
    }

    private func playFromLibrary(_ t: Track) {
        library.add([t])
        let list = library.tracks
        if let idx = list.firstIndex(where: { $0.id == t.id }) { audio.playQueue(list, startAt: idx) }
    }

    private func importPlaylist() {
        let text = importText.trimmingCharacters(in: .whitespacesAndNewlines)
        importText = ""
        guard !text.isEmpty, let url = URL(string: text), url.scheme == "https" else { return }
        Task {
            // Best-effort: resolve an Apple Music playlist URL to its iTunes ID and fetch tracks.
            if let id = applePlaylistID(from: url) {
                if let tracks = try? await Catalog.lookupAlbum(collectionID: id) {
                    await MainActor.run {
                        library.add(tracks)
                        let p = library.createPlaylist(name: "Импортировано")
                        tracks.forEach { library.addToPlaylist(p.id, trackID: $0.id) }
                    }
                }
            }
        }
    }

    private func applePlaylistID(from url: URL) -> Int? {
        // https://music.apple.com/.../playlist/<slug>/<numeric-id>
        let parts = url.pathComponents
        for p in parts.reversed() { if let n = Int(p) { return n } }
        return nil
    }
}

struct PlaylistDetailView: View {
    let playlistID: UUID
    @EnvironmentObject var audio: AudioEngine
    @EnvironmentObject var library: LibraryStore

    private var playlist: Playlist? { library.playlists.first { $0.id == playlistID } }

    var body: some View {
        Group {
            if let p = playlist {
                List {
                    ForEach(p.trackIDs.compactMap { library.track($0) }) { t in
                        TrackRow(track: t, isCurrent: t.id == audio.current?.id,
                                 onTap: {
                                     let all = p.trackIDs.compactMap { library.track($0) }
                                     if let i = all.firstIndex(where: { $0.id == t.id }) { audio.playQueue(all, startAt: i) }
                                 },
                                 onPlayNext: { audio.playNextInQueue(t) },
                                 onAddToQueue: { audio.appendToQueue(t) },
                                 onDownload: { downloadTrack(t) })
                        .swipeActions {
                            Button("Убрать", role: .destructive) { library.removeFromPlaylist(p.id, trackID: t.id) }
                        }
                    }
                }
                .navigationTitle(p.name)
            } else {
                Text("Плейлист не найден").foregroundStyle(.secondary)
            }
        }
    }
    private func downloadTrack(_ t: Track) {
        Task {
            if let saved = try? await audio.download(t) { library.upsert(saved) }
        }
    }
}

// MARK: - Browse (charts + history)

struct BrowseView: View {
    @EnvironmentObject var audio: AudioEngine
    @EnvironmentObject var library: LibraryStore
    @State private var chart: [Track] = []
    @State private var loading = true

    var body: some View {
        NavigationStack {
            List {
                if !library.recentTracks.isEmpty {
                    Section("История прослушиваний") {
                        ForEach(Array(library.recentTracks.prefix(10))) { t in
                            TrackRow(track: t, isCurrent: t.id == audio.current?.id,
                                     onTap: { play(library.recentTracks, t) })
                        }
                    }
                }
                Section("Популярное сейчас") {
                    if loading {
                        HStack { ProgressView(); Text("Загружаем…").foregroundStyle(.secondary) }
                    } else if chart.isEmpty {
                        Text("Нет данных. Проверьте интернет.").foregroundStyle(.secondary)
                    } else {
                        ForEach(chart) { t in
                            TrackRow(track: t, isCurrent: t.id == audio.current?.id,
                                     onTap: { play(chart, t) },
                                     onPlayNext: { audio.playNextInQueue(t) },
                                     onAddToQueue: { audio.appendToQueue(t) },
                                     onDownload: { downloadTrack(t) })
                        }
                    }
                }
            }
            .navigationTitle("Обзор")
            .task { await loadChart() }
            .refreshable { await loadChart() }
        }
    }

    private func loadChart() async {
        loading = true
        if let c = try? await Catalog.chartSongs() {
            await MainActor.run { chart = c; library.add(c); loading = false }
        } else { loading = false }
    }
    private func play(_ list: [Track], _ t: Track) {
        library.add(list)
        if let i = list.firstIndex(where: { $0.id == t.id }) { audio.playQueue(list, startAt: i) }
    }
    private func downloadTrack(_ t: Track) {
        Task { if let s = try? await audio.download(t) { library.upsert(s) } }
    }
}

// MARK: - Search

struct SearchView: View {
    @EnvironmentObject var audio: AudioEngine
    @EnvironmentObject var library: LibraryStore
    @State private var query = ""
    @State private var results: [Track] = []
    @State private var searching = false
    @State private var task: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Group {
                if query.isEmpty {
                    ContentUnavailableView("Поиск музыки",
                                           systemImage: "magnifyingglass",
                                           description: Text("Введите название трека или исполнителя"))
                } else if searching && results.isEmpty {
                    VStack(spacing: 12) { ProgressView(); Text("Ищем…").foregroundStyle(.secondary) }
                } else if results.isEmpty {
                    ContentUnavailableView("Ничего не найдено", systemImage: "magnifyingglass",
                                           description: Text("Попробуйте другое название"))
                } else {
                    List(results) { t in
                        TrackRow(track: t, isCurrent: t.id == audio.current?.id,
                                 onTap: { play(t) },
                                 onPlayNext: { audio.playNextInQueue(t) },
                                 onAddToQueue: { audio.appendToQueue(t) },
                                 onDownload: { downloadTrack(t) })
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("Поиск")
            .searchable(text: $query, prompt: "Треки и исполнители")
            .onChange(of: query) { _, q in scheduleSearch(q) }
        }
    }

    private func scheduleSearch(_ q: String) {
        task?.cancel()
        let trimmed = q.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { results = []; searching = false; return }
        searching = true
        task = Task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            let found = (try? await Catalog.searchSongs(query: trimmed)) ?? []
            guard !Task.isCancelled else { return }
            await MainActor.run { results = found; searching = false; library.add(found) }
        }
    }

    private func play(_ t: Track) {
        library.add(results)
        if let i = results.firstIndex(where: { $0.id == t.id }) { audio.playQueue(results, startAt: i) }
    }
    private func downloadTrack(_ t: Track) {
        Task { if let s = try? await audio.download(t) { library.upsert(s) } }
    }
}
