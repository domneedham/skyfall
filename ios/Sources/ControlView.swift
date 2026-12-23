import SkyfallRemote
import SwiftUI

/// The Mac's screen, what Skyfall is doing, and the way to ask for something.
struct ControlView: View {
    @Bindable var client: RemoteClient
    @State private var library = Library.shared
    @State private var launch = Launch.shared
    @State private var dictation = Dictation()
    @State private var draft = ""
    @State private var confirmsUnpair = false
    @State private var editsShortcuts = false
    /// A new shortcut made from an old request.
    @State private var newShortcut: MacShortcut?
    /// Only the Mac's screen, sideways, with what is needed on top of it.
    @State private var isFull = false
    @State private var isZoomed = false
    /// Fill the view with the Mac's front window, whichever that is.
    @AppStorage("showsWindow") private var showsWindow = false
    /// The phone's keyboard types on the Mac.
    @State private var typesOnMac = false
    @FocusState private var isTyping: Bool
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            layout
                .background { Backdrop() }
                .navigationTitle(client.pairing?.macName ?? "Mac")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(isFull ? .hidden : .visible, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { ConnectionDot(connection: client.connection) }
                    ToolbarItem(placement: .topBarTrailing) { menu }
                }
        }
        .background { MacKeyboard(isOn: $typesOnMac, send: client.act).frame(width: 1, height: 1) }
        .statusBarHidden(isFull)
        .persistentSystemOverlays(isFull ? .hidden : .automatic)
        .onChange(of: isFull) {
            isZoomed = false
            turn()
        }
        .onChange(of: isFull || isZoomed || showsWindow, initial: true) { client.setDetail(isFull || isZoomed || showsWindow) }
        .onChange(of: client.isInControl) { if !client.isInControl { typesOnMac = false } }
        .onChange(of: isConnected && phase == .active, initial: true) { _, stays in
            // Someone who watches the Mac does not touch the phone.
            UIApplication.shared.isIdleTimerDisabled = stays
        }
        .onChange(of: phase) { if phase == .background { dictation.cancel() } }
        .onChange(of: launch.wish) { grant() }
        .onChange(of: client.connection, initial: true) { grant() }
        .sheet(isPresented: $editsShortcuts) { ShortcutsView(library: library) }
        .sheet(item: $newShortcut) { shortcut in
            NavigationStack { ShortcutEditor(shortcut: shortcut) { library.shortcuts.append($0) } }
        }
        .confirmationDialog("Unpair this Mac?", isPresented: $confirmsUnpair, titleVisibility: .visible) {
            Button("Unpair", role: .destructive) { client.unpair() }
        } message: { Text("You need a new code from the Mac to connect again.") }
        .alert(
            "Skyfall", isPresented: Binding(get: { message != nil }, set: { if !$0 { client.notice = nil; dictation.problem = nil } })
        ) {
            if client.notice == nil, dictation.needsSettings {
                Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
                Button("Cancel", role: .cancel) {}
            } else {
                Button("OK") {}
            }
        } message: { Text(message ?? "") }
    }

    private var message: String? { client.notice ?? dictation.problem }
    private var isConnected: Bool { client.connection == .connected }

    private var menu: some View {
        Menu("More", systemImage: "ellipsis") {
            Button("Shortcuts\u{2026}", systemImage: "bolt") { editsShortcuts = true }
            Button("Clear Recent Requests", systemImage: "clock.badge.xmark") { library.clearHistory() }
                .disabled(library.history.isEmpty)
            Divider()
            if client.connection == .ended {
                Button("Connect", systemImage: "play.circle") { Task { await client.startSession() } }
            } else {
                Button("Reconnect", systemImage: "arrow.clockwise") { client.retry() }
                Button("End Session", systemImage: "stop.circle") {
                    dictation.cancel()
                    isTyping = false
                    isFull = false
                    client.endSession()
                }
            }
            Button("Unpair\u{2026}", systemImage: "xmark.circle", role: .destructive) { confirmsUnpair = true }
        }
    }

    // MARK: Layout

    @ViewBuilder private var layout: some View {
        if isFull {
            screen
                .background(.black)
                // Not the keyboard: the screen makes room for it.
                .ignoresSafeArea(.container)
                .overlay(alignment: .bottom) { if !typesOnMac { floating.environment(\.isOverPicture, true) } }
                .overlay(alignment: .topTrailing) {
                    GlassEffectContainer(spacing: 8) { VStack(spacing: 10) {
                        RoundButton(title: "Exit Full Screen", symbol: "arrow.down.right.and.arrow.up.left") { isFull = false }
                        windowMenu(isCompact: true)
                        controlButtons
                    } }
                    .environment(\.isOverPicture, true)
                    .padding(12)
                }
        } else if height == .compact {
            HStack(spacing: 0) {
                screen.background(.black).clipShape(.rect(cornerRadius: 22)).overlay(alignment: .bottom) { strip }
                activity.frame(width: 320)
            }
        } else {
            GeometryReader { space in
                VStack(spacing: 0) {
                    screen
                        .frame(height: screenHeight(in: space.size))
                        .background(.black)
                        .clipShape(.rect(cornerRadius: 22))
                        .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.12)).allowsHitTesting(false) }
                        .padding(.horizontal, 8)
                    strip
                    activity
                }
            }
            .animation(.snappy, value: isZoomed)
            .animation(.snappy, value: focus)
        }
    }

    /// As high as the picture is, and higher when there is more of it to see.
    private func screenHeight(in space: CGSize) -> CGFloat {
        let size = client.screen.size ?? CGSize(width: 16, height: 10)
        var height = (space.width - 16) * size.height / max(size.width, 1)
        if isZoomed { height = max(height, 320) }
        if let focus {
            // As the window is, but no taller than leaves room for the rest.
            height = min((space.width - 16) * focus.height * size.height / max(focus.width * size.width, 1), 380)
        }
        if screenProblem != nil { height = max(height, 240) }
        // The buttons under it, and what floats at the bottom.
        return min(height, max(120, space.height - (typesOnMac ? 56 : 180)))
    }

    private var screen: some View {
        MacScreen(
            screen: client.screen, isInControl: client.isInControl, focus: focus, front: frontWindow, act: { client.act(.pointer($0)) }, zoomed: { isZoomed = $0 }
        )
        .overlay {
            if let problem = screenProblem {
                ContentUnavailableView {
                    Label(problem.title, systemImage: problem.symbol)
                } description: { Text(problem.detail) } actions: {
                    if client.connection == .ended {
                        Button("Connect") { Task { await client.startSession() } }.buttonStyle(.glassProminent)
                    } else if !isConnected, client.connection != .connecting {
                        Button("Try Again") { client.retry() }.buttonStyle(.glass)
                    }
                }
                .background(.black.opacity(0.75))
            }
        }
    }

    private var screenProblem: (title: String, detail: String, symbol: String)? {
        switch client.connection {
        case .off, .connecting: client.screen.size == nil ? ("Connecting", "Looking for your Mac\u{2026}", "wifi") : nil
        case .ended: ("Session Ended", "This iPhone stays disconnected from your Mac until you tap Connect.", "power")
        case .lost(let why): ("Not Connected", why, "wifi.slash")
        case .refused(let why): ("Not Paired", why, "lock.slash")
        case .connected: client.pictureProblem.map { ("No Picture", $0, "eye.slash") }
        }
    }

    /// Under the picture: what touches do, and how to change that.
    private var strip: some View {
        HStack(spacing: 10) {
            windowMenu(isCompact: false)
            Spacer(minLength: 0)
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 10) {
                    controlButtons
                    RoundButton(title: "Full Screen", symbol: "arrow.up.left.and.arrow.down.right") {
                        isTyping = false
                        isFull = true
                    }
                    .disabled(client.screen.size == nil)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    private var focus: CGRect? {
        guard showsWindow, let window = client.windows.first else { return nil }
        return CGRect(x: window.x, y: window.y, width: window.width, height: window.height)
    }

    /// The app that "scroll down" and other requests without a name go to.
    private var frontApp: String? { client.status.front ?? client.windows.first?.app }

    /// Its window, to outline in the picture. None when it fills the screen anyway.
    private var frontWindow: CGRect? {
        guard focus == nil, let window = client.windows.first(where: { $0.app == frontApp }),
            window.width * window.height < 0.9
        else { return nil }
        return CGRect(x: window.x, y: window.y, width: window.width, height: window.height)
    }

    /// The whole screen, or one window. Another one comes to the front on the Mac.
    private func windowMenu(isCompact: Bool) -> some View {
        Menu {
            Toggle("Whole Screen", systemImage: "display", isOn: Binding(get: { !showsWindow }, set: { _ in showsWindow = false }))
            Section("Windows") {
                ForEach(client.windows) { window in
                    Toggle(isOn: Binding(get: { focus != nil && window.id == client.windows.first?.id }, set: { _ in
                        showsWindow = true
                        client.raise(window)
                    })) {
                        Text(window.app)
                        if !window.title.isEmpty, window.title != window.app { Text(window.title) }
                    }
                }
            }
        } label: {
            if isCompact {
                RoundLabel(symbol: showsWindow ? "macwindow" : "display", isOn: showsWindow)
            } else {
                HStack(spacing: 8) {
                    Image(systemName: focus == nil ? "display" : "macwindow")
                    VStack(alignment: .leading, spacing: 0) {
                        Text(frontApp ?? "Whole Screen").font(.subheadline.weight(.semibold))
                        if frontApp != nil {
                            Text(focus == nil ? "In front" : "Only this window").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    .contentShape(Capsule())
                    .glassEffect(.regular.interactive(), in: .capsule)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Window")
        .accessibilityValue((frontApp.map { "\($0) is in front, " } ?? "") + (focus == nil ? "whole screen shown" : "only its window shown"))
        .disabled(client.windows.isEmpty)
    }

    @ViewBuilder private var controlButtons: some View {
        Group {
            RoundButton(
                title: client.isInControl ? "Stop Controlling" : "Control with Touch", symbol: "cursorarrow", isOn: client.isInControl
            ) {
                if client.isInControl { client.releaseControl() } else { client.takeControl() }
            }
            RoundButton(title: "Keyboard", symbol: "keyboard", isOn: typesOnMac) {
                isTyping = false
                if typesOnMac { typesOnMac = false } else { client.takeControl { typesOnMac = true } }
            }
        }
        .disabled(!isConnected || client.status.isLocked)
    }

    /// What goes on now, then what was asked before.
    private var activity: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if let question = client.status.question {
                    QuestionCard(question: question, client: client).id(question.id)
                } else if client.status.phase != .idle {
                    StatusCard(status: client.status, client: client) { isTyping = true }
                }
                let past = typesOnMac ? [] : library.history.filter { client.status.phase == .idle || $0.id != client.status.requestID }
                if !past.isEmpty {
                    Text("Recent").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding([.top, .leading], 6)
                    VStack(spacing: 0) {
                        ForEach(past) { item in
                            if item != past.first { Divider().padding(.leading, 46) }
                            PastRow(past: item, canRun: isConnected && !client.status.isBusy) {
                                client.submit(item.text)
                            } edit: {
                                draft = item.text
                                isTyping = true
                            } save: {
                                newShortcut = MacShortcut(title: "", symbol: "sparkles", request: item.text)
                            } delete: {
                                library.remove(item)
                            }
                        }
                    }
                    .pageCard()
                } else if client.status.phase == .idle, !typesOnMac {
                    Text("Ask for something below. What you asked for stays here, on this iPhone only.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                        .padding(24)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .scrollDismissesKeyboard(.interactively)
        // Past requests pass under the glass.
        .safeAreaBar(edge: .bottom) { if !typesOnMac { controls } }
        .animation(.snappy, value: client.status)
        .animation(.snappy, value: library.history)
    }

    /// In full screen: the question or what goes on, and the microphone.
    private var floating: some View {
        HStack(alignment: .bottom, spacing: 12) {
            // A stack and not a group: it keeps the microphone at the side when empty.
            VStack(spacing: 0) {
                if dictation.isOn {
                    heard.padding(16).glassCard()
                } else if let question = client.status.question {
                    QuestionCard(question: question, client: client).id(question.id).frame(maxWidth: 440)
                } else if client.status.isBusy || client.status.isError || client.status.answer != nil {
                    StatusCard(status: client.status, client: client).frame(maxWidth: 440)
                }
            }
            .frame(maxWidth: .infinity)
            TalkButton(dictation: dictation, said: client.submit).disabled(!isConnected)
        }
        .padding(12)
        .animation(.snappy, value: client.status)
        .animation(.snappy, value: dictation.isOn)
    }

    private var heard: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(dictation.text.isEmpty ? "Listening\u{2026}" : dictation.text)
                .font(.headline)
                .foregroundStyle(dictation.text.isEmpty ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if dictation.isHandsFree { Button("Cancel") { dictation.cancel() } }
        }
    }

    private var controls: some View {
        VStack(spacing: 10) {
            if dictation.isOn { heard.padding(16).glassCard().padding(.horizontal, 14) } else { chips }
            input.padding(.horizontal, 14)
        }
        .padding(.vertical, 10)
        .animation(.snappy, value: dictation.isOn)
    }

    private var chips: some View {
        ScrollView(.horizontal) {
            GlassEffectContainer(spacing: 6) { HStack(spacing: 8) {
                ForEach(library.shortcuts) { shortcut in
                    Button { client.submit(shortcut.request) } label: {
                        Label(shortcut.title, systemImage: shortcut.symbol)
                    }
                    .disabled(!isConnected || client.status.isBusy)
                    .accessibilityHint(shortcut.request)
                }
                Button { editsShortcuts = true } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel("Edit Shortcuts")
            }
            .buttonStyle(GlassChip())
            .padding(.horizontal, 14) }
        }
        .scrollIndicators(.hidden)
        // The glass bends and lights up past the edge of the row.
        .scrollClipDisabled()
    }

    private var input: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField(client.status.asks == .words ? "Your answer, or something new" : "What should your Mac do?", text: $draft, axis: .vertical)
                .lineLimit(1...4)
                .focused($isTyping)
                .submitLabel(.send)
                .onSubmit(submitDraft)
                // Return adds a line in a field that grows.
                .onChange(of: draft) { if draft.contains("\n") { submitDraft() } }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 24))
            if draft.isEmpty {
                TalkButton(dictation: dictation, said: client.submit)
            } else {
                Button("Send", systemImage: "arrow.up", action: submitDraft)
                    .labelStyle(.iconOnly)
                    .font(.title3.bold())
                    .frame(width: 48, height: 48)
                    .foregroundStyle(.white)
                    .glassEffect(.regular.tint(.accentColor).interactive(), in: .circle)
            }
        }
        .disabled(!isConnected)
    }

    // MARK: Actions

    private func submitDraft() {
        let text = draft
        draft = ""
        isTyping = false
        client.submit(text)
    }

    /// What Siri or the Action button asked for, once the Mac is there.
    private func grant() {
        guard isConnected, let wish = launch.take() else { return }
        switch wish {
        case .request(let text): client.submit(text)
        case .talk:
            Task {
                await dictation.start()
                if dictation.isOn { dictation.goHandsFree(said: client.submit) }
            }
        }
    }

    /// Sideways for full screen, also when rotation is locked.
    private func turn() {
        guard UIDevice.current.userInterfaceIdiom == .phone,
            let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: isFull ? .landscapeRight : .portrait)) { _ in }
    }
}

private struct PastRow: View {
    let past: PastRequest
    let canRun: Bool
    let run: () -> Void
    let edit: () -> Void
    let save: () -> Void
    let delete: () -> Void

    var body: some View {
        Menu {
            Button("Run Again", systemImage: "arrow.clockwise", action: run).disabled(!canRun)
            Button("Change and Send", systemImage: "pencil", action: edit)
            Button("Save as Shortcut", systemImage: "bolt", action: save)
            Button("Delete", systemImage: "trash", role: .destructive, action: delete)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                symbol
                VStack(alignment: .leading, spacing: 2) {
                    Text(past.text).foregroundStyle(Color.primary).lineLimit(2)
                    if let detail = past.detail { Text(detail).font(.footnote).foregroundStyle(Color.secondary).lineLimit(2) }
                }
                Spacer(minLength: 0)
                Text(past.at, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            }
            .multilineTextAlignment(.leading)
            .padding(14)
            .contentShape(Rectangle())
        }
    }

    private var symbol: some View {
        switch past.outcome {
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Done")
        case .stopped: Image(systemName: "stop.circle.fill").foregroundStyle(.gray).accessibilityLabel("Stopped")
        case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).accessibilityLabel("Not finished")
        }
    }
}

/// Tap and speak, or hold while speaking; slide up to throw it away.
private struct TalkButton: View {
    let dictation: Dictation
    let said: (String) -> Void
    @State private var isHeld = false
    @State private var willCancel = false
    @State private var began = Date()
    /// Resets itself also when the system takes the touch away.
    @GestureState private var isTouched = false
    @Environment(\.isEnabled) private var isEnabled

    private var isListening: Bool { dictation.isOn && dictation.isHandsFree }

    var body: some View {
        Image(systemName: willCancel ? "xmark" : isListening ? "arrow.up" : "mic.fill")
            .font(.title3.bold())
            .frame(width: 48, height: 48)
            .foregroundStyle(.white)
            .glassEffect(.regular.tint(willCancel ? .gray : isHeld || isListening ? .red : .accentColor).interactive(), in: .circle)
            .contentShape(Circle())
            .opacity(isEnabled ? 1 : 0.4)
            .scaleEffect(isHeld ? 1.2 : 1)
            .animation(.snappy, value: isHeld)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isTouched) { _, touched, _ in touched = true }
                    .onChanged {
                        if !isHeld {
                            isHeld = true
                            began = Date()
                            if !isListening { Task { await dictation.start() } }
                        }
                        willCancel = $0.translation.height < -70
                    }
                    .onEnded { _ in
                        if !willCancel, !isListening, Date().timeIntervalSince(began) < 0.35 {
                            isHeld = false
                            dictation.goHandsFree(said: said)
                        } else {
                            end(sends: !willCancel)
                        }
                    }
            )
            .onChange(of: isTouched) {
                guard !isTouched else { return }
                // A normal end has said so by the next turn. A permission
                // question or a call has not: send nothing then.
                Task { @MainActor in
                    if isHeld, !isTouched {
                        isHeld = false
                        willCancel = false
                        if dictation.isOn { dictation.cancel() }
                    }
                }
            }
            .sensoryFeedback(.impact, trigger: isHeld)
            .accessibilityLabel(dictation.isOn ? "Stop and send" : "Talk")
            .accessibilityHint("Speak, then pause to send.")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                if dictation.isOn {
                    end(sends: true)
                } else {
                    Task {
                        await dictation.start()
                        if dictation.isOn { dictation.goHandsFree(said: said) }
                    }
                }
            }
    }

    private func end(sends: Bool) {
        isHeld = false
        willCancel = false
        guard sends else { return dictation.cancel() }
        Task { said(await dictation.finish()) }
    }
}

/// A round glass button, also over the Mac's picture.
private struct RoundButton: View {
    let title: String
    let symbol: String
    var isOn = false
    let action: () -> Void

    var body: some View {
        Button(action: action) { RoundLabel(symbol: symbol, isOn: isOn) }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct RoundLabel: View {
    let symbol: String
    var isOn = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isOverPicture) private var isOverPicture

    var body: some View {
        Image(systemName: symbol)
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .contentShape(Circle())
            .glassEffect(.regular.tint(isOn ? .accentColor : isOverPicture ? .black.opacity(0.4) : nil).interactive(), in: .circle)
            .opacity(isEnabled ? 1 : 0.4)
    }
}

private struct ConnectionDot: View {
    let connection: RemoteClient.Connection

    var body: some View {
        let (color, label): (Color, String) = switch connection {
        case .connected: (.green, "Connected")
        case .connecting: (.orange, "Connecting")
        case .ended: (.gray, "Session ended")
        default: (.red, "Not connected")
        }
        Circle().fill(color).frame(width: 10, height: 10).padding(8).accessibilityLabel(label)
    }
}

private struct QuestionCard: View {
    let question: RemoteQuestion
    let client: RemoteClient
    /// Face ID is up, or the answer is on its way.
    @State private var isAnswering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(question.title, systemImage: question.isRisky ? "exclamationmark.triangle.fill" : "hand.raised.fill")
                .font(.headline)
                .foregroundStyle(question.isRisky ? .orange : .primary)
            Text(question.detail).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button(role: .cancel) { client.send(.decline(questionID: question.id)) } label: {
                    Text(question.isRisky ? "Cancel" : "Don\u{2019}t Allow").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.white)
                Button { answer(.once) } label: {
                    Label(question.isRisky ? "Confirm" : "Allow Once", systemImage: "faceid").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(question.isRisky ? .orange : .accentColor)
                .disabled(isAnswering)
            }
            .controlSize(.large)
            if question.canAlwaysAllow {
                Button("Always allow this app") { answer(.always) }
                    .font(.subheadline.weight(.medium))
                    .tint(.white)
                    .frame(maxWidth: .infinity)
                    .disabled(isAnswering)
            }
        }
        .padding(16)
        .glassCard()
    }

    private func answer(_ choice: Approval) {
        isAnswering = true
        Task {
            await client.approve(question, choice)
            isAnswering = false
        }
    }
}

private struct StatusCard: View {
    let status: RemoteStatus
    let client: RemoteClient
    /// Begin to type; nil where there is no field.
    var answer: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                symbol
                VStack(alignment: .leading, spacing: 3) {
                    Text(status.request ?? "").font(.headline).lineLimit(2)
                    if let detail {
                        Text(detail).font(.subheadline).foregroundStyle(status.isError ? .red : .secondary).lineLimit(3)
                    }
                }
                Spacer(minLength: 0)
            }
            if let answer = status.answer, !answer.isEmpty {
                ScrollView { Text(answer).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 160)
                    .fixedSize(horizontal: false, vertical: true)
            }
            switch status.asks {
            case .yesOrNo:
                HStack(spacing: 10) {
                    Button { client.submit("no") } label: { Text(status.checksResult == true ? "Not Yet" : "No").frame(maxWidth: .infinity) }.buttonStyle(.bordered).tint(.white)
                    Button { client.submit("yes") } label: { Text(status.checksResult == true ? "All Good" : "Yes").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
                }
                .controlSize(.large)
            case .words:
                if let answer {
                    Button(action: answer) { Label("Answer", systemImage: "arrowshape.turn.up.left.fill").frame(maxWidth: .infinity) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
            case nil: EmptyView()
            }
            if status.canAskClaude == true {
                Button { client.send(.askClaude) } label: {
                    Label("Ask Claude", systemImage: "sparkles").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .controlSize(.large)
                Text("Sends the text of the front window on your Mac to Claude.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if status.isBusy || status.canUndo {
                HStack(spacing: 10) {
                    if status.isBusy {
                        Button("Stop", systemImage: "stop.fill", role: .destructive) { client.send(.stop) }.tint(.red)
                    }
                    if status.phase == .paused {
                        Button("Resume", systemImage: "play.fill") { client.send(.resume) }.tint(.white)
                    }
                    if status.canUndo {
                        Button("Undo", systemImage: "arrow.uturn.backward") { client.send(.undo) }.tint(.white)
                    }
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(16)
        .glassCard()
    }

    private var detail: String? {
        // The question is right below.
        if status.asks != nil { return nil }
        if let line = status.line { return line }
        switch status.phase {
        case .done: return status.answer == nil ? "Done" : nil
        case .stopped: return "Stopped"
        case .failed: return "Not finished"
        default: return status.steps.first { $0.status == .current }?.title ?? "Working\u{2026}"
        }
    }

    @ViewBuilder private var symbol: some View {
        switch status.phase {
        case _ where status.asks != nil: Image(systemName: "questionmark.circle.fill").foregroundStyle(.orange)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .stopped: Image(systemName: "stop.circle.fill").foregroundStyle(.secondary)
        case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
        case .paused: Image(systemName: "pause.circle.fill").foregroundStyle(.orange)
        default: ProgressView()
        }
    }
}
