import Foundation
import Testing
@testable import SkyfallCore

/// Commands for the Mac itself, and where "find" and "search" look.
@Suite struct MacCommandTests {
    private let safari = FrontAppInfo(name: "Safari", bundleId: "com.apple.Safari")
    private let mail = FrontAppInfo(name: "Mail", bundleId: "com.apple.mail")
    private let notes = FrontAppInfo(name: "Notes", bundleId: "com.apple.Notes")
    private let search = Element(
        id: "s", role: "AXTextField", label: "Search", x: 0, y: 0, width: 100, height: 20, enabled: true)
    private let link = Element(
        id: "l", role: "AXLink", label: "Red shoes", x: 0, y: 40, width: 100, height: 20, enabled: true)

    private let twin = Element(
        id: "t", role: "AXLink", label: "Red shoes again", x: 0, y: 80, width: 100, height: 20, enabled: true)

    /// What the rules do with a request, in short; "model" when they leave it.
    private func rule(_ task: String, front: FrontAppInfo?, elements: [Element] = []) -> String {
        let args = ActArgs(
            task: task, treeFile: nil, image: nil, threshold: 0.9, noVision: true, shortlist: nil,
            model: URL(fileURLWithPath: "/usr/bin/true"), litertLib: nil, dispatchDir: nil
        )
        var timings = Timings()
        guard let decision = cascadeRules(
            args, elements: elements, frontApp: front, timings: &timings, totalStarted: .now()
        ) else { return "model" }
        let steps = decision.actions.map { action -> String in
            switch action {
            case .press(let combo): return combo.keys
            case .mac(let control): return control.id
            case .type(let text, _): return "type \(text)"
            case .openURL(let url, _): return url
            case .click(let element, _, _): return "click \(element.label)"
            case .open(let app): return "open \(app.name)"
            case .scroll(let direction, _, _): return "scroll \(direction.rawValue)"
            default: return "\(action)"
            }
        }
        let more = decision.isFirstPart ? " ..." : decision.continues ? " ... \(decision.note ?? "")" : ""
        return steps.joined(separator: ", ") + more
    }

    @Test("Volume, brightness and playback, in any app", arguments: [
        ("turn the volume down", "volume_down"), ("Turn down the volume a bit, please.", "volume_down"),
        ("Can you turn it up a little?", "volume_up"), ("louder", "volume_up"), ("volume up", "volume_up"),
        ("raise the volume", "volume_up"), ("set the volume to 30%", "volume:30"), ("volume 50", "volume:50"),
        ("turn the volume down to 20 percent", "volume:20"), ("volume to max", "volume:100"),
        ("turn the volume all the way down", "volume:0"), ("mute", "mute"), ("mute the sound", "mute"),
        ("turn the sound off", "mute"), ("turn off the sound", "mute"), ("turn the sound back on", "unmute"),
        ("unmute", "unmute"), ("turn the brightness up", "brightness_up"),
        ("make the screen brighter", "brightness_up"), ("dim the screen", "brightness_down"),
        ("set brightness to 70 percent", "brightness:70"), ("pause the music", "play_pause"),
        ("skip this song", "next_track"), ("crank the volume up", "volume_up"), ("shut the sound off", "mute"),
        ("the screen is too bright", "brightness_down"), ("the music is too loud", "volume_down"), ("next song please", "next_track"),
    ])
    func macControls(_ task: String, _ expected: String) {
        for front in [safari, mail, notes] { #expect(rule(task, front: front) == expected) }
    }

    @Test("Words that only sound like the volume are something else", arguments: [
        "turn down the invitation", "turn off the lights", "mute this conversation", "set the volume to 300",
        "turn the volume into litres", "find the volume of a sphere", "sound design", "turn on notifications",
        "turn the screen off", "make it", "turn", "put it up on the wall", "set it to 50", "open the display settings", "volume two", "turn it off",
    ])
    func notTheVolume(_ task: String) {
        #expect(parseMacControl(task) == nil)
    }

    @Test("A Mute button on the screen comes before the Mac's sound")
    func muteOnScreen() {
        let button = Element(id: "m", role: "AXButton", label: "Mute", x: 0, y: 0, width: 40, height: 20, enabled: true)
        #expect(rule("mute", front: safari, elements: [button]) == "click Mute")
        #expect(rule("turn the sound off", front: safari, elements: [button]) == "mute")
    }

    @Test("Window and browser shortcuts", arguments: [
        ("take a screenshot", "cmd+shift+3"), ("minimise this window", "cmd+m"), ("hide this app", "cmd+h"),
        ("make this full screen", KeyCombo(machine: "ctrl+cmd+f")!.keys), ("show all windows", "ctrl+up"),
        ("open a private window", "cmd+shift+n"), ("bookmark this page", "cmd+d"),
        ("reopen the last tab", "cmd+shift+t"), ("make the text bigger", "cmd+="), ("zoom out", "cmd+-"),
    ])
    func shortcuts(_ task: String, _ expected: String) {
        #expect(rule(task, front: safari) == expected, "\(rule(task, front: safari))")
    }

    @Test("Browser shortcuts stay in the browser")
    func elsewhere() {
        #expect(rule("bookmark this page", front: notes) == "model")
        #expect(rule("open a private window", front: mail) == "model")
    }

    @Test("Something new is looked for on the web")
    func findOnTheWeb() {
        let google = "https://www.google.com/search?q="
        #expect(rule("Find a cheap flight to Lisbon.", front: safari, elements: [search, link])
            == google + "cheap%20flight%20to%20Lisbon")
        #expect(rule("find me a hotel in Rome", front: notes) == google + "hotel%20in%20Rome")
        #expect(rule("find flights to Lisbon", front: safari) == google + "flights%20to%20Lisbon")
        #expect(rule("google salt & pepper", front: notes) == google + "salt%20%26%20pepper")
        #expect(rule("search for vegan recipes", front: safari) == google + "vegan%20recipes")
        #expect(rule("find a good curry recipe and open the first one", front: safari)
            == google + "good%20curry%20recipe ... continues: open the first one")
    }

    @Test("On the page when it says so, or for a short word")
    func findOnThePage() {
        for task in ["find invoice", "find pizza on this page", "find the word flight", "find a price on this page"] {
            #expect(rule(task, front: safari) == "cmd+f", "\(task)")
        }
        // The page has it: which one is for the model.
        #expect(rule("find the red shoes", front: safari, elements: [link]) == "model")
    }

    @Test("In an app, in its own search")
    func findInApp() {
        #expect(rule("Can you find the email about the invoice?", front: mail, elements: [search]) == "type invoice, return")
        #expect(rule("find the email from the bank about the overdraft and draft a reply", front: mail, elements: [search])
            == "type bank overdraft, return ...")
        // A row in view is clicked, and the latest one is not a search.
        #expect(rule("find the email about red shoes", front: mail, elements: [search, link]) == "click Red shoes")
        #expect(rule("look for the email about red shoes", front: mail, elements: [search, link, twin]) == "model")
        #expect(rule("find a cheap hotel in Porto", front: mail, elements: [search]).hasPrefix("https://www.google.com"))
        #expect(rule("find a receipt from Dana", front: mail, elements: [search]) == "type receipt Dana, return")
        #expect(rule("find my flight confirmation", front: mail, elements: [search]) == "type flight confirmation, return")
        #expect(rule("find the latest email", front: mail, elements: [search]) == "model")
        #expect(rule("can you find the email about the invoice", front: safari) == "open Mail ...")
    }

    @Test("What comes after a search is not searched for")
    func searchAndThen() {
        #expect(rule("search for vegan lasagne recipes and open the first one", front: safari, elements: [search])
            == "type vegan lasagne recipes, return ...")
        #expect(rule("search for salt and pepper", front: safari, elements: [search]) == "type salt and pepper, return")
        #expect(rule("search youtube for cats and then play the first one", front: safari)
            == "https://www.youtube.com/results?search_query=cats ... continues: play the first one")
        for whole in ["rock and play guitar", "drag and drop", "wash and go", "bed and breakfast, Paris", "now and then"] {
            #expect(splitSearch(whole).rest == nil, "\(whole)")
        }
    }

    @Test("Sites by name")
    func sites() {
        #expect(rule("play lofi beats on youtube", front: safari) == "https://www.youtube.com/results?search_query=lofi%20beats")
        #expect(rule("play something on YouTube", front: safari) == "https://www.youtube.com")
        #expect(rule("go to the github page for skyfall", front: safari) == "https://github.com/search?q=skyfall")
        #expect(rule("open github", front: safari) == "https://github.com")
    }

    @Test("Playing something goes to Music", arguments: [
        ("play Adele", "open Music, play:Adele"), ("Play hello by Adele.", "open Music, play:hello:Adele"),
        ("put on some jazz", "open Music, play:jazz"), ("listen to Arctic Monkeys", "open Music, play:Arctic Monkeys"),
        ("play some Christmas music", "open Music, play:Christmas music"), ("play my favourite songs", "open Music, play:favourite songs"),
        ("Play my replay 2026 playlist", "open Music, play:replay 2026 playlist"), ("play Adele on Apple Music", "open Music, play:Adele"),
        ("play Adele and then open Notes", "open Music, play:Adele ... continues: open Notes"),
        ("play some music", "play_pause"), ("play Chess", "open Chess"), ("open Apple Music", "open Music"),
    ])
    func music(_ task: String, _ expected: String) { #expect(rule(task, front: safari) == expected) }

    @Test("What is played from the library")
    func library() {
        let library = MusicLibrary(
            playlists: [.init(id: "p1", name: "Favourite Songs"), .init(id: "p2", name: "Replay 2025"), .init(id: "p3", name: "Replay 2026")],
            tracks: [
                .init(id: "1", name: "505", artist: "Arctic Monkeys", album: "Favourite Worst Nightmare", genre: "Alternative"),
                .init(id: "2", name: "Cornerstone", artist: "Arctic Monkeys", album: "Humbug", genre: "Alternative"),
                .init(id: "3", name: "Hello", artist: "Lionel Richie", album: "Can\u{2019}t Slow Down", genre: "Pop"),
                .init(id: "4", name: "Halo", artist: "Beyonc\u{E9}", album: "I Am", genre: "Pop"),
            ])
        let expected: [(String, String?, MusicPick?)] = [
            ("favourite songs", nil, .playlist(id: "p1")), ("favorite songs", nil, .playlist(id: "p1")),
            ("replay 2026 playlist", nil, .playlist(id: "p3")), ("replay 2025", nil, .playlist(id: "p2")),
            ("replay", nil, .playlist(id: "p3")), ("replay 2019", nil, nil),
            ("artic monkeys", nil, .tracks(ids: ["1", "2"])), ("arctic monkeys songs", nil, .tracks(ids: ["1", "2"])),
            ("Cornerstone", "artic monkeys", .tracks(ids: ["2"])), ("hello", "Adele", nil), ("hello", nil, .tracks(ids: ["3"])),
            ("beyonce", nil, .tracks(ids: ["4"])), ("pop music", nil, .tracks(ids: ["3", "4"])), ("Adele", nil, nil),
            ("jazz", nil, nil), ("humbug", nil, .tracks(ids: ["2"])),
        ]
        for (wanted, performer, pick) in expected { #expect(pickMusic(wanted, by: performer, in: library) == pick, "\(wanted)") }
    }

    @Test("Playing something on the screen does not", arguments: [
        "play the video", "play it", "play the first one", "play this", "put on the kettle", "play red shoes",
    ])
    func notMusic(_ task: String) { #expect(rule(task, front: safari, elements: [link]) == "model") }

    @Test("The app an answer names")
    func appAnswers() {
        for answer in ["Apple Music", "Music", "in apple music please", "the Music app", "I meant Music."] {
            #expect(appAnswer(answer)?.name == "Music", "\(answer)")
        }
        for other in ["scroll down", "yes", "the second one", "play Adele"] { #expect(appAnswer(other) == nil, "\(other)") }
    }

    @Test("A message in Mail is Mail's")
    func messages() {
        #expect(rule("open the second message", front: mail) == "model")
        #expect(rule("open messages", front: mail) == "open Messages")
        #expect(rule("find the message from Dana in messages", front: mail).hasPrefix("open Messages"))
        #expect(rule("open the message from Dana", front: notes).hasPrefix("open Messages"))
    }

    @Test("Do this, then that")
    func chains() {
        #expect(rule("turn the volume down and then open Notes", front: safari) == "volume_down, open Notes")
        #expect(rule("mute the sound, then scroll down", front: safari) == "mute, scroll down")
        #expect(parseRequest("scroll down and then type Hello World")
            == .compound([.scroll(.down, amount: 1), .type(text: "Hello World")]))
        #expect(rule("close this tab and open Notes", front: safari) == "cmd+w, open Notes")
        #expect(rule("open a new tab and search for pizza", front: safari) == "cmd+t ... continues: search for pizza")
        #expect(rule("go back and forth", front: safari) == "model")
        #expect(rule("scroll down and tell me what it says", front: safari)
            == "scroll down ... continues: tell me what it says")
        #expect(rule("go back, and scroll down", front: safari) == "cmd+[, scroll down")
    }

    @Test func anythingOfAnArtist() {
        for said in ["Play Adele's top songs", "play Adele’s songs", "play the best songs by Adele", "play songs by Adele"] {
            let request = playRequest(said)
            #expect(request?.wanted == "Adele" && request?.performer == nil, "\(said)")
        }
        #expect(playRequest("play hello by Adele")?.performer == "Adele")
        #expect(playRequest("Play my replay 2026 playlist")?.wanted == "replay 2026 playlist")
    }

    @Test func popups() {
        func button(_ label: String, dialog: String? = nil) -> Element {
            var element = Element(id: "b", role: "AXButton", label: label, x: 0, y: 0, width: 20, height: 20, enabled: true)
            element.dialog = dialog
            return element
        }
        let window = [button("close button"), button("Close Tab"), link]
        for said in ["Close that pop-up", "close the popup please", "get rid of the cookie banner", "dismiss this",
                     "close this newsletter pop up", "Can you close that annoying ad?"] {
            // Never the window or the tab.
            #expect(rule(said, front: safari, elements: window) == "escape", "\(said)")
            #expect(rule(said, front: safari, elements: window + [button("Close dialog"), button("Subscribe")]) == "click Close dialog")
            #expect(rule(said, front: safari, elements: window + [button("×")]) == "click ×")
        }
        #expect(rule("close that pop-up", front: safari, elements: [button("Close"), button("No thanks", dialog: "Sign up"), button("Close")]) == "click No thanks")
        for other in ["close this tab", "close the window", "close Safari", "close the ad campaign", "close it"] {
            #expect(!isPopupDismissal(other), "\(other)")
        }
    }

    @Test func searchesSaidOnAPhone() {
        for front in [safari, FrontAppInfo(name: "Music", bundleId: "com.apple.Music"), notes] {
            for said in ["Open YouTube and search for nothing nowhere", "go to YouTube and look up nothing nowhere", "on youtube search nothing nowhere"] {
                #expect(rule(said, front: front) == "https://www.youtube.com/results?search_query=nothing%20nowhere", "\(said)")
            }
        }
        #expect(rule("Search nothing, nowhere", front: safari) == "https://www.google.com/search?q=nothing,%20nowhere")
        #expect(rule("search red boots", front: mail, elements: [search]) == "type red boots, return")
        #expect(rule("Search YouTube for cats", front: safari) == "https://www.youtube.com/results?search_query=cats")
        for kept in ["search my mail", "search for cats", "search this page for shoes", "search the web for cats"] {
            #expect(withSearchFor(kept) == kept)
        }
    }
}
