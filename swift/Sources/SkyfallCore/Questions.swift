import Foundation

// ---------------------------------------------------------------------------
// Questions Skyfall asks, and what counts as an answer to them
//
// "Did you mean X?" names a control and takes a yes or a no. "There are 28 controls called X"
// takes the name next to the one that is meant: the answer picks the control,
// and the request that led to the question goes on with it.
// ---------------------------------------------------------------------------

/// A question that yes and no answer. Any other gets no such buttons.
public func isYesNoQuestion(_ question: String) -> Bool {
    question.hasPrefix("Did you mean ") || isResultCheck(question)
}

private let resultCheck = "Did that work?"

/// Steps were done, and only the person can tell whether that was all.
public func resultQuestion(_ said: String) -> String { "\(said) \(resultCheck)" }
public func isResultCheck(_ question: String) -> Bool { question.hasSuffix(resultCheck) }

/// Yes or no to that question, in the words people use for it; nil for
/// anything else.
public func resultAnswer(_ text: String) -> Bool? {
    let said = words(text).joined(separator: " ")
    if ["all good", "good", "great", "perfect", "done", "all done", "that worked", "it worked", "that did it", "looks good",
        "it did", "yes it did", "yes that worked", "yes it worked", "thats it", "that s it"].contains(said) { return true }
    if ["not yet", "not quite", "not done", "it didn t", "it didnt", "that didn t work", "it didn t work", "that didnt work",
        "it didnt work", "didn t work", "didnt work", "no it didn t", "no it didnt"].contains(said) { return false }
    return nil
}

/// For a request nothing fits: a yes would have nothing to act on.
func unsureQuestion(_ request: String) -> String {
    let request = request.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!?")))
    return "I'm not sure what to do about \u{201C}\(request)\u{201D}. Can you say it another way?"
}

private let twinOpening = "controls called \u{201C}"
private let twinClosing = "\u{201D}. Say the name next to the one you mean."

func twinQuestion(_ element: Element, count: Int) -> String {
    "There are \(count) \(twinOpening)\(element.label)\(twinClosing)"
}

/// The name the controls share, when this is the question about them.
public func twinLabel(inQuestion question: String) -> String? {
    guard let start = question.range(of: twinOpening), question.hasSuffix(twinClosing) else { return nil }
    return String(question[start.upperBound...].dropLast(twinClosing.count))
}

/// Openings of a new request, beyond the verb sets of the cascade.
private let requestOpenings: Set<String> = [
    "add", "type", "write", "enter", "put", "create", "make", "search", "look", "launch", "start",
    "stop", "cancel", "set", "say", "tell", "remind", "summarize", "read", "copy", "paste", "save", "enable",
    "disable", "what", "who", "whose", "where", "when", "why", "how", "is", "are", "do", "does",
    "can", "could", "please", "hey",
]
/// Words of an answer that name nothing: "I meant the one from ...".
private let answerFiller: Set<String> = [
    "i", "mean", "meant", "want", "one", "by", "from", "with", "next", "near", "beside", "at", "s",
    "called", "named", "says", "is",
]

private func namingWords(_ answer: String) -> [String] {
    words(answer).filter { !rankingStopWords.contains($0) && !answerFiller.contains($0) }
}

/// "The Owala cup" names something; "open Safari" is a request of its own.
public func namesChoice(_ answer: String) -> Bool {
    guard let first = words(answer).first, !namingWords(answer).isEmpty else { return false }
    return !requestOpenings.contains(first) && !SELECTION_VERBS.contains(first)
        && !OPERATION_VERBS.contains(first) && !KEYBOARD_VERBS.contains(first)
        && parseRequest(answer) == nil
}

/// The app an answer names: "Apple Music", "in Spotify", "the Notes app".
public func appAnswer(_ answer: String) -> AppRef? {
    var name = withoutPoliteEnding(withoutPoliteOpening(answer)).lowercased()
    for opening in ["i mean ", "i meant ", "in ", "on ", "with ", "use ", "the ", "open "] where name.hasPrefix(opening) {
        name = String(name.dropFirst(opening.count))
    }
    if name.hasSuffix(" app") { name = String(name.dropLast(4)) }
    return AppIndex.shared.named(name)
}

/// The request that led to a question, now in the app the answer named.
public func answeredDecision(_ request: String, app: AppRef, elements: [Element]) -> Decision {
    var decision = Decision(task: request, stage: .rule, actions: [.open(app: app)])
    if app.bundleId == "com.apple.Music", let play = playPlan(request, elements: [], frontApp: nil) {
        decision.actions = play.steps
        decision.continues = play.continues
        decision.note = play.note
        return decision
    }
    decision.continues = true
    decision.note = "continues: " + (playRequest(request).map { "search for \($0.wanted)" } ?? request)
    return decision
}

public enum TwinAnswer: Sendable {
    case chosen(Element)
    /// The answer fits none of them, or several.
    case unclear(question: String)
    /// The controls are no longer on screen.
    case gone
}

/// The control called `label` that the answer names.
public func twinNamed(_ answer: String, label: String, in elements: [Element]) -> TwinAnswer {
    let twins = Dictionary(grouping: elements.filter { $0.enabled && $0.label == label }, by: \.role)
        .values.max { ($0.count, $1[0].role) < ($1.count, $0[0].role) } ?? []
    guard let first = twins.first, twins.count > 1 else { return .gone }
    switch settleTwin(first, in: elements, task: namingWords(answer).joined(separator: " ")) {
    case .settled(let element): return .chosen(element)
    case .ambiguous(let count): return .unclear(question: twinQuestion(first, count: count))
    }
}

/// The click an answer led to. `goesOn`: the request has more to it.
public func chosenDecision(_ element: Element, request: String, goesOn: Bool) -> Decision {
    let (x, y) = element.center
    var decision = Decision(
        task: request, stage: .rule, element: element, click: Click(x: x, y: y), p: 1.0,
        note: "the answer named \(element.context ?? element.label)",
        actions: [.click(element: element, x: x, y: y)]
    )
    decision.isFirstPart = goesOn || goalParts(request, payload: nil).count > 1
    return decision
}
