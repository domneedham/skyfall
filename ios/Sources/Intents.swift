import AppIntents
import Foundation
import Observation

/// What Siri, the Action button or a widget asked for while the app opens.
@MainActor @Observable
final class Launch {
    enum Wish: Equatable { case request(String), talk }
    static let shared = Launch()

    private(set) var wish: Wish?
    private var at = Date.distantPast

    func want(_ wish: Wish) {
        self.wish = wish
        at = Date()
    }

    /// Hands it over once. A Mac found minutes later must not start to act.
    func take() -> Wish? {
        defer { wish = nil }
        return Date().timeIntervalSince(at) < 30 ? wish : nil
    }
}

struct TalkToMac: AppIntent {
    static let title: LocalizedStringResource = "Talk to My Mac"
    static let description = IntentDescription("Opens Skyfall and listens for what your Mac should do.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        Launch.shared.want(.talk)
        return .result()
    }
}

struct AskMac: AppIntent {
    static let title: LocalizedStringResource = "Ask My Mac"
    static let description = IntentDescription("Sends a request to your Mac.")
    static let openAppWhenRun = true

    @Parameter(title: "Request", requestValueDialog: "What should your Mac do?")
    var request: String

    static var parameterSummary: some ParameterSummary { Summary("Ask my Mac to \(\.$request)") }

    @MainActor func perform() async throws -> some IntentResult {
        Launch.shared.want(.request(request))
        return .result()
    }
}

struct RunMacShortcut: AppIntent {
    static let title: LocalizedStringResource = "Run Mac Shortcut"
    static let description = IntentDescription("Runs one of your Skyfall shortcuts on your Mac.")
    static let openAppWhenRun = true

    @Parameter(title: "Shortcut") var shortcut: ShortcutEntity

    init() {}
    init(_ shortcut: ShortcutEntity) { self.shortcut = shortcut }

    static var parameterSummary: some ParameterSummary { Summary("Run \(\.$shortcut) on my Mac") }

    @MainActor func perform() async throws -> some IntentResult {
        Launch.shared.want(.request(shortcut.request))
        return .result()
    }
}

struct ShortcutEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mac Shortcut"
    static let defaultQuery = ShortcutQuery()

    let id: UUID
    let title: String
    let symbol: String
    let request: String

    init(_ shortcut: MacShortcut) {
        id = shortcut.id
        title = shortcut.title
        symbol = shortcut.symbol
        request = shortcut.request
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(request)", image: .init(systemName: symbol))
    }
}

struct ShortcutQuery: EntityQuery {
    @MainActor func entities(for identifiers: [UUID]) async throws -> [ShortcutEntity] {
        Library.shared.shortcuts.filter { identifiers.contains($0.id) }.map(ShortcutEntity.init)
    }

    @MainActor func suggestedEntities() async throws -> [ShortcutEntity] { Library.shared.shortcuts.map(ShortcutEntity.init) }
}

struct SkyfallShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: TalkToMac(), phrases: ["Talk to \(.applicationName)", "Talk to my Mac with \(.applicationName)"],
            shortTitle: "Talk to My Mac", systemImageName: "mic.fill"
        )
        AppShortcut(
            intent: RunMacShortcut(), phrases: ["Run \(\.$shortcut) with \(.applicationName)", "\(\.$shortcut) in \(.applicationName)"],
            shortTitle: "Run a Shortcut", systemImageName: "bolt.fill"
        )
        AppShortcut(
            intent: AskMac(), phrases: ["Ask \(.applicationName)"], shortTitle: "Ask My Mac", systemImageName: "text.bubble.fill"
        )
    }
}
