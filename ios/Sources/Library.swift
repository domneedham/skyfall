import Foundation
import Observation

/// A request worth one tap.
struct MacShortcut: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var symbol: String
    var request: String

    static let symbols = [
        "sparkles", "safari", "play.rectangle", "terminal", "note.text", "envelope", "message", "calendar", "music.note",
        "playpause", "folder", "photo", "magnifyingglass", "arrow.down", "eye", "house", "bolt", "star",
    ]
}

/// One finished request.
struct PastRequest: Codable, Identifiable, Equatable {
    enum Outcome: String, Codable { case done, stopped, failed }
    var id: String
    var text: String
    var outcome: Outcome
    var detail: String?
    var at: Date
}

/// Shortcuts and history, on this phone only.
@MainActor @Observable
final class Library {
    static let shared = Library()

    var shortcuts: [MacShortcut] { didSet { Self.save(shortcuts, "shortcuts") } }
    private(set) var history: [PastRequest] { didSet { Self.save(history, "history") } }

    private init() {
        shortcuts = Self.load("shortcuts") ?? [
            MacShortcut(title: "What\u{2019}s open?", symbol: "eye", request: "What is on the screen?"),
            MacShortcut(title: "YouTube", symbol: "play.rectangle", request: "Open youtube.com"),
            MacShortcut(title: "T3 Code", symbol: "terminal", request: "Open T3 Code"),
            MacShortcut(title: "Scroll down", symbol: "arrow.down", request: "Scroll down"),
        ]
        history = Self.load("history") ?? []
    }

    /// Once for each request, however often the Mac reports its end.
    func add(_ past: PastRequest) {
        // "All good" came after the end.
        if let index = history.firstIndex(where: { $0.id == past.id }), history[index].outcome != past.outcome {
            history[index].outcome = past.outcome
            history[index].detail = past.detail
            return
        }
        // Also not again after it was deleted here.
        guard past.id != UserDefaults.standard.string(forKey: "lastPast"), !history.contains(where: { $0.id == past.id })
        else { return }
        UserDefaults.standard.set(past.id, forKey: "lastPast")
        history = [past] + history.prefix(49)
    }

    func remove(_ past: PastRequest) { history.removeAll { $0.id == past.id } }
    func clearHistory() { history = [] }

    private nonisolated static func url(_ name: String) -> URL {
        URL.applicationSupportDirectory.appending(path: "\(name).json")
    }

    private nonisolated static func load<T: Decodable>(_ name: String) -> T? {
        (try? Data(contentsOf: url(name))).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private static func save(_ value: some Encodable, _ name: String) {
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        // Readable after the first unlock: a request may end with the phone locked.
        try? JSONEncoder().encode(value).write(to: url(name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
