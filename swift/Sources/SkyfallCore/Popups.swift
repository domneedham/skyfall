import Foundation

// "Close that pop-up": the button that closes it when the screen has one,
// Escape when it has none. Never the window's or the tab's own close button.

private let popupNouns: Set<String> = [
    "popup", "popups", "dialog", "dialogue", "banner", "modal", "overlay", "advert", "ad", "newsletter", "cookies",
]
private let popupFillers: Set<String> = [
    "this", "that", "the", "it", "a", "annoying", "sign", "up", "signup", "cookie", "email", "subscribe", "box",
    "window", "thing", "message", "notice", "form", "on", "screen", "page", "website", "site", "for", "me",
]

/// True for "close that pop-up", "get rid of the cookie banner", "dismiss
/// this". Every word must fit, so "close the ad campaign" is left alone.
public func isPopupDismissal(_ task: String) -> Bool {
    let said = withoutPoliteEnding(withoutPoliteOpening(task)).lowercased()
        .replacingOccurrences(of: "pop-up", with: "popup").replacingOccurrences(of: "pop up", with: "popup")
    guard let verb = ["close out of ", "close ", "dismiss ", "get rid of ", "exit out of ", "exit ", "x out of ", "hide "]
        .first(where: { said.hasPrefix($0) }) else { return false }
    let named = words(String(said.dropFirst(verb.count)))
    if verb == "dismiss ", ["this", "that", "it"].contains(named.joined(separator: " ")) { return true }
    return named.contains(where: popupNouns.contains) && named.allSatisfy { popupNouns.contains($0) || popupFillers.contains($0) }
}

/// The control that closes the pop-up in front.
func popupCloser(_ elements: [Element]) -> Element? {
    let elsewhere: Set<String> = [
        "tab", "tabs", "window", "sidebar", "menu", "all", "app", "account", "issue", "file", "search", "player",
    ]
    func rank(_ element: Element) -> Int? {
        guard element.enabled, element.menu == nil, ["AXButton", "AXLink", "AXImage", "AXGroup"].contains(element.role)
        else { return nil }
        let bare = element.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let label = words(bare)
        let score: Int
        if ["×", "✕", "✖", "╳", "x"].contains(bare) {
            score = 1
        } else if let first = label.first, first == "close" || first == "dismiss", label.count <= 5,
            Set(label).isDisjoint(with: elsewhere) {
            // A window calls its own red button "close button".
            if bare == "close button", element.dialog == nil { return nil }
            score = label.contains(where: popupNouns.contains) ? 0 : 1
        } else if ["no thanks", "no thank you", "not now", "maybe later"].contains(label.joined(separator: " ")) {
            score = 2
        } else {
            return nil
        }
        return element.dialog == nil ? score + 3 : score
    }
    // A page adds its pop-up last.
    return elements.enumerated().compactMap { index, element in rank(element).map { (rank: $0, index: index) } }
        .min { ($0.rank, -$0.index) < ($1.rank, -$1.index) }.map { elements[$0.index] }
}

func popupPlan(_ task: String, elements: [Element]) -> InstantPlan? {
    guard isPopupDismissal(task) else { return nil }
    guard let closer = popupCloser(elements) else {
        return InstantPlan(
            steps: [.press(KeyCombo(modifiers: [], key: "escape"))], continues: false, note: "close pop-up", confirmation: false
        )
    }
    return InstantPlan(
        steps: [.click(element: closer, x: closer.center.x, y: closer.center.y)], continues: false,
        note: "close pop-up", confirmation: false
    )
}

/// "Search red shoes" is "search for red shoes". Left alone when what follows
/// says where to search ("search YouTube for cats", "search my mail").
func withSearchFor(_ task: String) -> String {
    let request = withoutPoliteOpening(task)
    guard request.lowercased().hasPrefix("search ") else { return task }
    let object = String(request.dropFirst("search ".count))
    let tokens = appTokens(object)
    let places: Set<String> = [
        "for", "the", "this", "that", "it", "my", "in", "on", "within", "through", "here", "bar", "box", "field", "again",
        "google", "youtube", "wikipedia", "github", "reddit", "arxiv", "online",
    ]
    guard let first = tokens.first, !places.contains(first), !tokens.contains("for"), impliedApp(request) == nil
    else { return task }
    return "search for " + object
}
