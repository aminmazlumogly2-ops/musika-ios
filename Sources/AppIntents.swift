import Foundation

// MARK: - Deep links (musicapp://)
// Status: enabled via onOpenURL in RootView (App.swift).
// AppShortcuts/Siri control uses custom entities — omitted (shortcut: free-text params not allowed by AppIntents).

enum DeepLink {
    /// musicapp://play?q=... or musicapp://import?q=...
    static func query(from url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "q" })?.value
    }
}
