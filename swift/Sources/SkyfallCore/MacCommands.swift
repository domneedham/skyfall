import Foundation

// ---------------------------------------------------------------------------
// Everyday Mac commands
//
// Sound, brightness and playback belong to the Mac, not to the app in front,
// so they are actions of their own: no app's shortcut stands for them ("turn
// it down" is never zoom). Below them, the rules for "find ..." and "search
// for ... and open the first one", which need to know where they are asked.
// ---------------------------------------------------------------------------

/// Something the Mac itself does.
public enum MacControl: Sendable, Equatable {
    case volumeUp, volumeDown, mute, unmute
    /// Percent, 0 to 100.
    case volume(Int)
    case brightnessUp, brightnessDown
    case brightness(Int)
    case playPause, nextTrack, previousTrack
    /// A song, an artist, an album, a playlist or a kind of music, in Music.
    case play(String, by: String?)

    /// "Turn the volume up", for the steps and the cards.
    public var title: String {
        switch self {
        case .volumeUp: return "Turn the volume up"
        case .volumeDown: return "Turn the volume down"
        case .mute: return "Mute the sound"
        case .unmute: return "Unmute the sound"
        case .volume(let percent): return "Set the volume to \(percent)%"
        case .brightnessUp: return "Turn the brightness up"
        case .brightnessDown: return "Turn the brightness down"
        case .brightness(let percent): return "Set the brightness to \(percent)%"
        case .playPause: return "Play or pause"
        case .nextTrack: return "Next track"
        case .previousTrack: return "Previous track"
        case .play(let wanted, let performer): return "Play \(wanted)" + (performer.map { " by \($0)" } ?? "")
        }
    }

    /// Compact identity: "volume_up", "volume:30".
    public var id: String {
        switch self {
        case .volumeUp: return "volume_up"
        case .volumeDown: return "volume_down"
        case .mute: return "mute"
        case .unmute: return "unmute"
        case .volume(let percent): return "volume:\(percent)"
        case .brightnessUp: return "brightness_up"
        case .brightnessDown: return "brightness_down"
        case .brightness(let percent): return "brightness:\(percent)"
        case .playPause: return "play_pause"
        case .nextTrack: return "next_track"
        case .previousTrack: return "previous_track"
        case .play(let wanted, let performer): return "play:\(wanted)" + (performer.map { ":\($0)" } ?? "")
        }
    }
}

private let fillerWords: Set<String> = [
    "the", "my", "a", "bit", "little", "slightly", "lot", "some", "mac", "macs", "computer", "computers", "on", "of",
    "this", "level", "more", "it",
]
private let soundWords: Set<String> = ["volume", "sound", "audio"]
private let brightnessWords: Set<String> = ["brightness", "screen", "display"]
private let amounts: [String: Int] = [
    "max": 100, "maximum": 100, "full": 100, "half": 50, "halfway": 50, "minimum": 0, "min": 0, "zero": 0,
]

/// "Turn the volume down a bit", "volume to 30%", "make the screen brighter".
/// Nil when any word is left over: "turn down the invitation" is no volume.
func parseMacControl(_ lowered: String) -> MacControl? {
    let all = lowered.replacingOccurrences(of: "%", with: " percent ")
        .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    let said = all.filter { !fillerWords.contains($0) }
    guard !said.isEmpty, said.count <= 6 else { return nil }

    switch said.joined(separator: " ") {
    case "turn up", "louder", "make louder", "too quiet", "is too quiet", "sound is too quiet": return .volumeUp
    case "turn down", "quieter", "make quieter", "softer", "too loud", "is too loud", "sound is too loud",
         "music is too loud":
        return .volumeDown
    case "mute", "mute everything", "silence", "silence everything": return .mute
    case "unmute": return .unmute
    case "make screen brighter", "make display brighter", "brighten screen", "brighten display", "screen brighter",
         "screen is too dark", "screen is too dim":
        return .brightnessUp
    case "make screen darker", "make display darker", "make screen dimmer", "dim screen", "dim display",
         "screen dimmer", "darken screen", "screen is too bright":
        return .brightnessDown
    case "play music", "play something", "put on music", "listen to music", "start music", "pause music", "pause song", "stop music", "resume music", "unpause music", "play pause":
        return .playPause
    case "next song", "next track", "skip song", "skip track", "skip to next song", "play next song":
        return .nextTrack
    case "previous song", "previous track", "last song", "play previous song", "go back song": return .previousTrack
    default: break
    }

    // One thing, and only words that say how much of it.
    let things = said.filter { soundWords.contains($0) || brightnessWords.contains($0) }
    guard let thing = things.first else { return nil }
    let isSound = soundWords.contains(thing)
    guard things.allSatisfy({ soundWords.contains($0) == isSound }) else { return nil }
    var rest = said.filter { !things.contains($0) }
    if isSound {
        if rest == ["mute"] || rest == ["turn", "off"] || rest == ["off"] || rest == ["shut", "off"] || rest == ["silence"] { return .mute }
        if rest == ["unmute"] || rest == ["turn", "back"] || (rest == ["turn"] && all.contains("on")) { return .unmute }
    }
    // "The screen down" says nothing about brightness.
    guard isSound || things.contains("brightness") else { return nil }

    if let last = rest.last, last == "percent" { rest.removeLast() }
    let numbers = rest.compactMap { Int($0) ?? amounts[$0] }
    let verbs: Set<String> = [
        "turn", "set", "put", "raise", "increase", "lower", "reduce", "decrease", "change", "bring", "make", "to",
        "at", "up", "down", "higher", "louder", "quieter", "all", "way", "crank", "boost", "bump",
    ]
    guard rest.allSatisfy({ verbs.contains($0) || Int($0) != nil || amounts[$0] != nil }), numbers.count <= 1
    else { return nil }
    if let number = numbers.first {
        // "Up by 10" is not "to 10", and "by" is left over above.
        guard (0...100).contains(number) else { return nil }
        return isSound ? .volume(number) : .brightness(number)
    }
    let up = !Set(rest).isDisjoint(with: ["up", "raise", "increase", "higher", "louder"])
    let down = !Set(rest).isDisjoint(with: ["down", "lower", "reduce", "decrease", "quieter"])
    guard up != down else { return nil }
    if rest.contains("all") || rest.contains("way") {
        // Never a black screen: nobody could see how to undo it.
        return isSound ? .volume(up ? 100 : 0) : .brightness(up ? 100 : 10)
    }
    if isSound { return up ? .volumeUp : .volumeDown }
    return up ? .brightnessUp : .brightnessDown
}

/// Shortcuts that are the same in every app.
private let everywhereKeys: [(phrases: Set<String>, keys: String)] = [
    (["take a screenshot", "take screenshot", "screenshot", "screenshot this", "take a screen shot",
      "take a screenshot of the screen", "take a screenshot of my screen", "grab a screenshot", "get a screenshot",
      "screenshot the screen", "take a picture of the screen"], "cmd+shift+3"),
    (["minimise", "minimize", "minimise this", "minimize this", "minimise window", "minimize window",
      "minimise the window", "minimize the window", "minimise this window", "minimize this window"], "cmd+m"),
    (["hide this app", "hide the app", "hide this", "hide this window", "hide the window"], "cmd+h"),
    (["full screen", "fullscreen", "go full screen", "make it full screen", "make this full screen",
      "make this window full screen", "make the window full screen", "enter full screen", "exit full screen",
      "leave full screen", "get out of full screen"], "ctrl+cmd+f"),
    (["mission control", "open mission control", "show all windows", "show all my windows",
      "show me all my windows"], "ctrl+up"),
    (["spotlight", "open spotlight"], "cmd+space"),
]

func parseEverywhereKeys(_ lowered: String) -> KeyCombo? {
    everywhereKeys.first { $0.phrases.contains(lowered) }.flatMap { KeyCombo(machine: $0.keys) }
}

/// Browser commands by their `keymap.json` name.
private let browserPhrases: [(name: String, phrases: Set<String>)] = [
    ("private_window", Set(["", "open ", "open up ", "start ", "make "].flatMap { verb in
        ["a ", "an ", "a new ", "new ", ""].flatMap { article in
            ["private window", "private browsing window", "incognito window", "private tab", "incognito tab"]
                .map { verb + article + $0 }
        }
    })),
    ("bookmark", ["bookmark this", "bookmark this page", "bookmark the page", "bookmark this site",
                  "bookmark this website", "add a bookmark", "add this to my bookmarks",
                  "add this page to my bookmarks", "save this page to my bookmarks",
                  "save this page as a bookmark", "save this as a bookmark"]),
    ("reopen_tab", ["reopen the last tab", "reopen last tab", "reopen that tab", "reopen the closed tab",
                    "reopen closed tab", "bring back the last tab", "bring back that tab",
                    "open the tab i just closed", "reopen the tab i just closed", "get back the tab i closed",
                    "bring back the tab i closed", "undo close tab"]),
]

func parseBrowserShortcut(_ lowered: String) -> String? {
    browserPhrases.first { $0.phrases.contains(lowered) }?.name
}

// ---------------------------------------------------------------------------
// Searching
// ---------------------------------------------------------------------------

/// What can follow a search in the same breath.
private let afterSearchVerbs: Set<String> = [
    "open", "click", "play", "show", "pick", "choose", "select", "go", "press", "tap", "read", "scroll", "copy",
    "save", "bookmark", "download", "reply", "draft", "forward", "move", "send", "tell", "add", "watch", "keep",
]
/// The word after that verb: it points at a result. "Rock and play guitar"
/// has none, so it stays one search.
private let resultPointers: Set<String> = [
    "the", "it", "its", "that", "this", "them", "one", "first", "second", "third", "top", "a", "me", "to", "down",
    "any", "whatever",
]

/// "Vegan recipes and open the first one" -> ("Vegan recipes", "open the
/// first one"). The rest is nil when all of it is the search.
func splitSearch(_ text: String) -> (query: String, rest: String?) {
    let trim = CharacterSet(charactersIn: " ,.!?")
    func cut(_ range: Range<String.Index>) -> (String, String?) {
        let rest = String(text[range.upperBound...]).trimmingCharacters(in: trim)
        return (String(text[..<range.lowerBound]).trimmingCharacters(in: trim), rest.isEmpty ? nil : rest)
    }
    guard quotedString(text) == nil else { return (text, nil) }
    // "Then" alone can be part of a title; only a verb after it splits.
    for connector in [" and then ", ", then ", " then ", " and ", ", "] {
        var from = text.startIndex
        while let range = text.range(of: connector, options: .caseInsensitive, range: from..<text.endIndex) {
            let next = words(String(text[range.upperBound...]))
            let points = next.count >= 2 && resultPointers.contains(next[1])
            if let verb = next.first, afterSearchVerbs.contains(verb), points || connector.contains("then"),
                range.lowerBound > text.startIndex {
                return cut(range)
            }
            from = range.upperBound
        }
    }
    return (text, nil)
}

/// A query as part of an address. "Salt & pepper" keeps its "&".
func queryEncoded(_ query: String) -> String {
    var allowed = CharacterSet.urlQueryAllowed
    allowed.remove(charactersIn: "&+=#?/;")
    return query.addingPercentEncoding(withAllowedCharacters: allowed) ?? query
}

private func isBrowser(_ app: FrontAppInfo?, keymap: Keymap?) -> Bool {
    guard let app else { return false }
    if let id = app.bundleId, let keymap {
        return keymap.browsers.contains { id == $0 || id.hasPrefix($0 + ".") }
    }
    return app.name == BROWSER_APP
}

/// Opens the results for `query`, in the browser in front when there is one.
func webSearchPlan(_ query: String, rest: String?, frontApp: FrontAppInfo?, keymap: Keymap?) -> InstantPlan? {
    let trimmed = query.trimmingCharacters(in: CharacterSet(charactersIn: " .,!?"))
    guard !trimmed.isEmpty, let url = validateHTTPURL("https://www.google.com/search?q=" + queryEncoded(trimmed))
    else { return nil }
    var browser: AppRef?
    if isBrowser(frontApp, keymap: keymap), let name = frontApp?.name { browser = AppIndex.shared.resolve(name).singleApp }
    return InstantPlan(
        steps: [.openURL(url: url, browser: browser)], continues: rest != nil,
        note: rest.map { "continues: \($0)" } ?? "web search"
    )
}

/// Openings of a thing that is not on the screen yet: "find a cheap flight".
private let somethingNew = [
    "me ", "us ", "a ", "an ", "some ", "out ", "how to ", "the best ", "the cheapest ", "the nearest ", "the closest ",
    "best ", "cheap ", "cheapest ",
]
/// Things an app keeps, and the words that say which: "the email about X".
private let keptThings: Set<String> = [
    "email", "emails", "mail", "message", "messages", "note", "notes", "reminder", "reminders", "file", "files",
    "document", "documents", "event", "events", "meeting", "photo", "photos", "conversation", "chat", "song", "one",
]
private let whichWords: Set<String> = [
    "about", "from", "with", "called", "named", "titled", "for", "saying", "says", "on", "that", "mentioning", "to",
]
private let plainWords: Set<String> = [
    "the", "a", "an", "my", "latest", "newest", "last", "recent", "first", "old", "any", "all", "i", "which",
]

/// What to look for in an app's own search box: "the email from the bank
/// about the overdraft" -> "bank overdraft". Nil when only the thing itself
/// is named: "the latest email" is a row, not a search.
func searchWords(_ object: String) -> String? {
    let kept = object.split(separator: " ").map(String.init).filter { word in
        let plain = word.lowercased().trimmingCharacters(in: .punctuationCharacters)
        return !plainWords.contains(plain) && !keptThings.contains(plain) && !whichWords.contains(plain)
    }
    return kept.isEmpty ? nil : kept.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " .,!?"))
}

let findVerbs = ["find ", "look for "]

/// Things nobody keeps in an app: they are found on the web wherever it is
/// asked. "Find a receipt" in Mail is about Mail.
private let webThings: Set<String> = [
    "cheap", "cheapest", "best", "nearest", "flight", "flights", "hotel", "hotels", "restaurant", "restaurants",
    "somewhere", "tickets",
]

enum FindPlan {
    case plan(InstantPlan)
    /// Look on the page (the app's Find).
    case page
    /// The screen decides: leave it to the model.
    case model
}

/// Where "find X" looks. The page only when the request says so or X is a
/// short term; something new is on the web; a thing the app keeps is in the
/// app's own search.
func findPlan(_ task: String, elements: [Element], frontApp: FrontAppInfo?, keymap: Keymap?) -> FindPlan {
    let request = withoutPoliteEnding(withoutPoliteOpening(task))
    guard let verb = findVerbs.first(where: { request.lowercased().hasPrefix($0) }) else { return .page }
    let object = String(request.dropFirst(verb.count)).trimmingCharacters(in: .whitespaces)
    let lowered = object.lowercased()
    let tokens = appTokens(task)
    let inPage = [["this", "page"], ["on", "the", "page"], ["in", "this", "document"], ["the", "word"], ["here"]]
    if inPage.contains(where: { firstTokenRun(tokens, $0) != nil }) { return .page }

    let (wanted, rest) = splitSearch(object)
    let browser = isBrowser(frontApp, keymap: keymap)
    let onTheWeb = appTokens(wanted).contains { webThings.contains($0) }
        && !appTokens(wanted).contains { keptThings.contains($0) || $0 == "confirmation" }
    if browser || onTheWeb || searchFieldTarget(elements) == nil {
        if let opening = somethingNew.first(where: { lowered.hasPrefix($0) }) {
            // "Find me a hotel" and "find out who won" are about the rest.
            let query = ["me ", "us ", "out "].contains(opening) ? String(wanted.dropFirst(opening.count)) : wanted
            return webSearchPlan(searchQuery(query), rest: rest, frontApp: frontApp, keymap: keymap).map { .plan($0) } ?? .model
        }
        if onTheWeb, !["the ", "my "].contains(where: { lowered.hasPrefix($0) }) {
            return webSearchPlan(wanted, rest: rest, frontApp: frontApp, keymap: keymap).map { .plan($0) } ?? .model
        }
        guard browser else { return .page }
        let definite = ["the ", "my ", "this ", "that "].contains { lowered.hasPrefix($0) }
        if wanted.split(separator: " ").count < 3 { return definite ? .model : .page }
        if definite || inPageRequest(wanted, elements: elements) { return .model }
        return webSearchPlan(wanted, rest: rest, frontApp: frontApp, keymap: keymap).map { .plan($0) } ?? .model
    }
    // An app with a search box of its own. What is already in view needs no
    // search.
    guard let field = searchFieldTarget(elements), let query = searchWords(wanted) else { return .model }
    let queryWords = words(query)
    let rows = elements.filter { element in
        guard element.enabled, element.role != "AXMenuBarItem", !isTextField(element.role) else { return false }
        let label = words(element.label)
        return queryWords.allSatisfy(label.contains)
    }
    if rows.count == 1, let row = rows.first {
        return .plan(InstantPlan(
            steps: [.click(element: row, x: row.center.x, y: row.center.y)],
            continues: false, note: "find: in view", isFirstPart: rest != nil
        ))
    }
    if !rows.isEmpty { return .model }
    return .plan(InstantPlan(
        steps: [.type(text: query, into: field), .press(KeyCombo(modifiers: [], key: "return"))],
        continues: false, note: "search in \(debugQuote(field.label))", isFirstPart: rest != nil
    ))
}

/// "Google cheap flights", and "search for X" in a browser whose page has no
/// search box. A product name after "google" is no search.
func webSearchRequest(
    _ task: String, elements: [Element], frontApp: FrontAppInfo?, keymap: Keymap?
) -> InstantPlan? {
    let request = withoutPoliteEnding(withoutPoliteOpening(task))
    let lowered = request.lowercased()
    let products: Set<String> = [
        "maps", "docs", "drive", "calendar", "chrome", "sheets", "slides", "photos", "translate", "mail", "earth",
        "meet", "play", "news", "keep", "for", "account", "search",
    ]
    var object: String?
    if lowered.hasPrefix("google "), let next = words(String(lowered.dropFirst(7))).first, !products.contains(next) {
        object = String(request.dropFirst(7))
    } else if isBrowser(frontApp, keymap: keymap), searchFieldTarget(elements) == nil,
        impliedApp(request) == nil, let payload = isSearchRequest(request) ? typingPayload(request) : nil,
        !inPageRequest(request, elements: []) {
        object = payload
    }
    guard let object else { return nil }
    let (query, rest) = splitSearch(object)
    return webSearchPlan(query, rest: rest, frontApp: frontApp, keymap: keymap)
}

/// "Play hello by Adele" -> ("hello", "Adele"). Nil when it is not about
/// music, or points at something on the screen.
func playRequest(_ task: String) -> (wanted: String, performer: String?, rest: String?)? {
    let request = withoutPoliteEnding(withoutPoliteOpening(task))
    let lowered = request.lowercased()
    guard let verb = ["play me ", "play ", "listen to ", "put on some ", "put on a song by ", "put on the song "]
        .first(where: { lowered.hasPrefix($0) }) else { return nil }
    var (wanted, rest) = splitSearch(String(request.dropFirst(verb.count)))
    for place in ["apple music", "music", "the music app", "itunes"] {
        for link in [" on ", " in ", " from ", " with "] where wanted.lowercased().hasSuffix(link + place) {
            wanted = String(wanted.dropLast(link.count + place.count))
        }
    }
    let kinds = ["some ", "songs by ", "a song by ", "something by ", "music by ", "the song ", "the album ", "the artist ",
                 "the playlist ", "my playlist ", "my "]
    while let kind = kinds.first(where: { wanted.lowercased().hasPrefix($0) }) { wanted = String(wanted.dropFirst(kind.count)) }
    let tokens = appTokens(wanted)
    // "Play it", "play the first one", "play this video", "play it on Netflix".
    let pointing: Set<String> = ["it", "this", "that", "these", "one", "ones", "video", "videos", "movie", "film", "episode", "game",
                                 "games", "result", "youtube", "netflix", "spotify", "again", "button", "sound", "recording"]
    guard let first = tokens.first, tokens.count <= 8, Set(tokens).isDisjoint(with: pointing),
        !["with", "around", "against", "first", "next", "last"].contains(first)
    else { return nil }
    var performer: String?
    if let by = wanted.range(of: " by ", options: [.caseInsensitive, .backwards]) {
        performer = String(wanted[by.upperBound...])
        wanted = String(wanted[..<by.lowerBound])
    }
    // "Adele's top songs", "the best songs by Adele": anything of theirs.
    let hits = "(?:(?:top|best|greatest|biggest|most popular) )?(?:songs?|hits|tracks|music)"
    if let by = performer {
        if wanted.range(of: "^(?:the )?\(hits)$", options: [.regularExpression, .caseInsensitive]) != nil { (wanted, performer) = (by, nil) }
    } else if let end = wanted.range(of: "['’]s? \(hits)$", options: [.regularExpression, .caseInsensitive]) {
        wanted = String(wanted[..<end.lowerBound])
    }
    return (wanted, performer, rest)
}

func playPlan(_ task: String, elements: [Element], frontApp: FrontAppInfo?) -> InstantPlan? {
    guard let (wanted, performer, rest) = playRequest(task) else { return nil }
    // "Play Chess" is the app.
    if performer == nil, let app = AppIndex.shared.named(wanted) {
        return InstantPlan(steps: [.open(app: app)], continues: rest != nil, note: rest.map { "continues: \($0)" })
    }
    guard case .found(let music) = AppIndex.shared.resolve("music") else { return nil }
    if frontApp?.name != music.name {
        // A page that shows it plays it itself.
        let said = words(wanted)
        let isShown = elements.contains { element in
            let label = words(element.label)
            return element.enabled && !isTextField(element.role) && said.allSatisfy(label.contains)
        }
        if isShown { return nil }
    }
    return InstantPlan(
        steps: [.open(app: music), .mac(.play(wanted, by: performer))], continues: rest != nil,
        note: rest.map { "continues: \($0)" } ?? "music"
    )
}

/// "Search for Adele" in Music when its search field is not on the screen.
func musicSearchPlan(_ task: String, elements: [Element], frontApp: FrontAppInfo?) -> InstantPlan? {
    let request = withoutPoliteOpening(task)
    guard frontApp?.bundleId == "com.apple.Music", searchFieldTarget(elements) == nil, isSearchRequest(request),
        let payload = typingPayload(request)
    else { return nil }
    let (query, rest) = splitSearch(payload)
    return InstantPlan(
        steps: [
            .press(KeyCombo(machine: "cmd+f")!), .type(text: searchQuery(query), into: nil),
            .press(KeyCombo(modifiers: [], key: "return")),
        ],
        continues: rest != nil, note: rest.map { "continues: \($0)" } ?? "search in Music"
    )
}

/// Apps whose own rows are messages: "the second message" there is one of
/// them, not the Messages app.
private let messageApps: Set<String> = [
    "mail", "outlook", "microsoft outlook", "spark", "airmail", "mimestream", "thunderbird", "slack", "whatsapp",
    "telegram", "signal", "discord", "microsoft teams", "messenger",
]

func meansOwnMessages(_ task: String, frontApp: FrontAppInfo?) -> Bool {
    guard let name = frontApp?.name.lowercased(), messageApps.contains(name) else { return false }
    let tokens = appTokens(task)
    // "Open Messages", "in Messages", "a text message" mean the app.
    let named = [["in", "messages"], ["to", "messages"], ["messages", "app"], ["text"], ["imessage"]]
    guard !named.contains(where: { firstTokenRun(tokens, $0) != nil }) else { return false }
    return tokens.contains("message") || (tokens.contains("messages") && tokens.count > 2)
}
