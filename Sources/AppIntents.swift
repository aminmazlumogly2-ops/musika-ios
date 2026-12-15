import Foundation
import AppIntents
import SwiftUI

// MARK: - AppIntents (Siri / Shortcuts) + deep links
// Status: enabled. Fallback: musicapp://play?q=... handled in RootView.

struct PlayMusicIntent: AppIntent {
    static var title: LocalizedStringResource = "Играть музыку"
    static var description = IntentDescription("Найти трек и начать воспроизведение")
    static var openAppWhenRun = true

    @Parameter(title: "Запрос") var query: String

    static var parameterSummary: some ParameterSummary {
        Summary("Играть \(\.$query)")
    }

    func perform() async throws -> some IntentResult {
        // Поиск открывает приложение — RootView подхватит запрос через onOpenURL нельзя из intent,
        // поэтому сразу играем здесь (процесс приложения поднят интентом).
        let results = (try? await Catalog.searchSongs(query: query, limit: 10)) ?? []
        if let t = results.first {
            await MainActor.run {
                AudioEngine.shared.playQueue(results, startAt: 0)
            }
        }
        return .result()
    }
}

struct AppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlayMusicIntent(query: .init(title: "Запрос", value: "")),
            phrases: [
                "Играть \(\.$query) в \(.applicationName)",
                "Включи \(\.$query) в \(.applicationName)"
            ],
            shortTitle: "Играть музыку",
            systemImageName: "music.note"
        )
    }
}

// MARK: - Deep link handler helpers (musicapp://)

enum DeepLink {
    /// musicapp://play?q=... or musicapp://import?q=...
    static func query(from url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "q" })?.value
    }
}
