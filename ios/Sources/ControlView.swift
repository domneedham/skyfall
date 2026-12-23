import SkyfallRemote
import SwiftUI

/// The Mac's screen, what Skyfall is doing, and the way to ask for something.
struct ControlView: View {
    @Bindable var client: RemoteClient
    @State private var dictation = Dictation()
    @State private var draft = ""
    @State private var confirmsUnpair = false
    /// Only the Mac's screen, sideways, with what is needed on top of it.
    @State private var isFull = false
    @FocusState private var isTyping: Bool
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            layout
                .background(Color.black)
                .navigationTitle(client.pairing?.macName ?? "Mac")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(isFull ? .hidden : .visible, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { ConnectionDot(connection: client.connection) }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu("More", systemImage: "ellipsis") {
                            Button("Reconnect", systemImage: "arrow.clockwise") { client.retry() }
                            Button("Unpair\u{2026}", systemImage: "xmark.circle", role: .destructive) { confirmsUnpair = true }
                        }
                    }
                }
        }
        .statusBarHidden(isFull)
        .persistentSystemOverlays(isFull ? .hidden : .automatic)
        .onChange(of: isFull) { turn() }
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

    @ViewBuilder private var layout: some View {
        if isFull {
            screen
                .ignoresSafeArea()
                .overlay(alignment: .bottom) { floating }
                .overlay(alignment: .topTrailing) {
                    RoundButton(title: "Exit Full Screen", symbol: "arrow.down.right.and.arrow.up.left") { isFull = false }
                        .padding(12)
                }
        } else if height == .compact {
            HStack(spacing: 0) {
                screenWithButton
                controls.frame(width: 320)
            }
        } else {
            VStack(spacing: 0) {
                screenWithButton
                controls
            }
        }
    }

    private var screenWithButton: some View {
        screen.overlay(alignment: .bottomTrailing) {
            if client.picture != nil, client.connection == .connected {
                RoundButton(title: "Full Screen", symbol: "arrow.up.left.and.arrow.down.right") {
                    isTyping = false
                    isFull = true
                }
                .padding(12)
            }
        }
    }

    /// In full screen: the question or what goes on, and the microphone.
    private var floating: some View {
        HStack(alignment: .bottom, spacing: 12) {
            Group {
                if dictation.isOn {
                    Text(dictation.text.isEmpty ? "Listening\u{2026}" : dictation.text)
                        .font(.headline)
                        .padding(14)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                } else if let question = client.status.question {
                    QuestionCard(question: question, client: client).id(question.id).frame(maxWidth: 440)
                } else if client.status.isBusy || client.status.isError || client.status.answer != nil {
                    StatusCard(status: client.status, client: client).frame(maxWidth: 440)
                }
            }
            .frame(maxWidth: .infinity)
            TalkButton(dictation: dictation) { submit($0) }
                .disabled(client.connection != .connected)
        }
        .padding(12)
        .animation(.snappy, value: client.status)
        .animation(.snappy, value: dictation.isOn)
    }

    /// Sideways for full screen, also when rotation is locked.
    private func turn() {
        guard UIDevice.current.userInterfaceIdiom == .phone,
            let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: isFull ? .landscapeRight : .portrait)) { _ in }
    }

    private var screen: some View {
        MacScreen(picture: client.picture) { client.wantsDetail = $0 > 1.3 }
            .overlay {
                if let text = screenProblem {
                    ContentUnavailableView {
                        Label(text.title, systemImage: text.symbol)
                    } description: { Text(text.detail) } actions: {
                        if client.connection != .connected, client.connection != .connecting {
                            Button("Try Again") { client.retry() }.buttonStyle(.bordered)
                        }
                    }
                    .background(.black.opacity(0.75))
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { isTyping = false }
    }

    private var screenProblem: (title: String, detail: String, symbol: String)? {
        switch client.connection {
        case .off, .connecting: client.picture == nil ? ("Connecting", "Looking for your Mac\u{2026}", "wifi") : nil
        case .lost(let why): ("Not Connected", why, "wifi.slash")
        case .refused(let why): ("Not Paired", why, "lock.slash")
        case .connected: client.pictureProblem.map { ("No Picture", $0, "eye.slash") }
        }
    }

    private var controls: some View {
        VStack(spacing: 12) {
            if let question = client.status.question {
                QuestionCard(question: question, client: client).id(question.id)
            } else if client.status.phase != .idle {
                StatusCard(status: client.status, client: client)
            }
            if dictation.isOn {
                Text(dictation.text.isEmpty ? "Listening\u{2026}" : dictation.text)
                    .font(.title3)
                    .foregroundStyle(dictation.text.isEmpty ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
            input
        }
        .padding(14)
        .frame(maxHeight: height == .compact ? .infinity : nil, alignment: .bottom)
        .background(Color(.systemGroupedBackground))
        .animation(.snappy, value: client.status)
        .animation(.snappy, value: dictation.isOn)
    }

    private var input: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("What should your Mac do?", text: $draft, axis: .vertical)
                .lineLimit(1...4)
                .focused($isTyping)
                .submitLabel(.send)
                .onSubmit(submitDraft)
                // Return adds a line in a field that grows.
                .onChange(of: draft) { if draft.contains("\n") { submitDraft() } }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24))
            if draft.isEmpty {
                TalkButton(dictation: dictation) { submit($0) }
            } else {
                Button("Send", systemImage: "arrow.up", action: submitDraft)
                    .labelStyle(.iconOnly)
                    .font(.title3.bold())
                    .frame(width: 48, height: 48)
                    .background(.tint, in: Circle())
                    .foregroundStyle(.white)
            }
        }
        .disabled(client.connection != .connected)
    }

    private func submitDraft() {
        let text = draft
        draft = ""
        isTyping = false
        submit(text)
    }

    private func submit(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        client.send(.submit(text: text))
    }
}

/// Hold to talk; slide up to throw it away.
private struct TalkButton: View {
    let dictation: Dictation
    let said: (String) -> Void
    @State private var isHeld = false
    @State private var willCancel = false
    /// Resets itself also when the system takes the touch away.
    @GestureState private var isTouched = false

    var body: some View {
        Image(systemName: willCancel ? "xmark" : "mic.fill")
            .font(.title3.bold())
            .frame(width: 48, height: 48)
            .background(willCancel ? AnyShapeStyle(.gray) : isHeld ? AnyShapeStyle(.red) : AnyShapeStyle(.tint), in: Circle())
            .foregroundStyle(.white)
            .scaleEffect(isHeld ? 1.2 : 1)
            .animation(.snappy, value: isHeld)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isTouched) { _, touched, _ in touched = true }
                    .onChanged {
                        if !isHeld {
                            isHeld = true
                            Task { await dictation.start() }
                        }
                        willCancel = $0.translation.height < -70
                    }
                    .onEnded { _ in end(sends: !willCancel) }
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
            .accessibilityHint("Hold to talk. Slide up to cancel.")
            .accessibilityAddTraits(.isButton)
            // A held touch is no use with VoiceOver: tap to start, tap to send.
            .accessibilityAction {
                if dictation.isOn { end(sends: true) } else { Task { await dictation.start() } }
            }
    }

    private func end(sends: Bool) {
        isHeld = false
        willCancel = false
        guard sends else { return dictation.cancel() }
        Task { said(await dictation.finish()) }
    }
}

/// A button that stays readable on any picture.
private struct RoundButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(title, systemImage: symbol, action: action)
            .labelStyle(.iconOnly)
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .background(.black.opacity(0.6), in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.25)))
    }
}

private struct ConnectionDot: View {
    let connection: RemoteClient.Connection

    var body: some View {
        let (color, label): (Color, String) = switch connection {
        case .connected: (.green, "Connected")
        case .connecting: (.orange, "Connecting")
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
                    .font(.subheadline)
                    .frame(maxWidth: .infinity)
                    .disabled(isAnswering)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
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
            if status.isBusy || status.canUndo {
                HStack(spacing: 10) {
                    if status.isBusy {
                        Button("Stop", systemImage: "stop.fill", role: .destructive) { client.send(.stop) }.tint(.red)
                    }
                    if status.phase == .paused {
                        Button("Resume", systemImage: "play.fill") { client.send(.resume) }
                    }
                    if status.canUndo {
                        Button("Undo", systemImage: "arrow.uturn.backward") { client.send(.undo) }
                    }
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }

    private var detail: String? {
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
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .stopped: Image(systemName: "stop.circle.fill").foregroundStyle(.secondary)
        case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
        case .paused: Image(systemName: "pause.circle.fill").foregroundStyle(.orange)
        default: ProgressView()
        }
    }
}

/// Pinch to zoom, drag to look around, double-tap to go in and out.
private struct MacScreen: View {
    let picture: UIImage?
    let zoomed: (CGFloat) -> Void
    @State private var scale: CGFloat = 1
    @State private var offset = CGSize.zero
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag = CGSize.zero

    var body: some View {
        GeometryReader { space in
            if let picture {
                let zoom = min(max(scale * pinch, 1), 8)
                let shown = clamp(
                    CGSize(width: offset.width + drag.width, height: offset.height + drag.height), zoom, picture.size, space.size
                )
                Image(uiImage: picture)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: space.size.width, height: space.size.height)
                    .scaleEffect(zoom)
                    .offset(shown)
                    .gesture(
                        DragGesture()
                            .updating($drag) { value, drag, _ in drag = value.translation }
                            .onEnded {
                                offset = clamp(
                                    CGSize(width: offset.width + $0.translation.width, height: offset.height + $0.translation.height),
                                    scale, picture.size, space.size
                                )
                            }
                            .simultaneously(with: MagnifyGesture()
                                .updating($pinch) { value, pinch, _ in pinch = value.magnification }
                                .onEnded {
                                    scale = min(max(scale * $0.magnification, 1), 8)
                                    offset = clamp(offset, scale, picture.size, space.size)
                                })
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.snappy) {
                            scale = scale > 1 ? 1 : 2.5
                            offset = .zero
                        }
                    }
                    .accessibilityLabel("Your Mac\u{2019}s screen")
            }
        }
        .clipped()
        .onChange(of: scale, initial: true) { zoomed(scale) }
    }

    /// Never past the edge of the picture.
    private func clamp(_ offset: CGSize, _ zoom: CGFloat, _ picture: CGSize, _ space: CGSize) -> CGSize {
        guard picture.width > 0, picture.height > 0 else { return .zero }
        let fit = min(space.width / picture.width, space.height / picture.height)
        let x = max(0, (picture.width * fit * zoom - space.width) / 2)
        let y = max(0, (picture.height * fit * zoom - space.height) / 2)
        return CGSize(width: min(max(offset.width, -x), x), height: min(max(offset.height, -y), y))
    }
}
