import SkyfallCore
import SkyfallSession
import SwiftUI

// ---------------------------------------------------------------------------
// Settings › Models: whether a stuck request may go to Claude, and the button
// on the card that sends one there.
// ---------------------------------------------------------------------------

extension ClaudeHelpSettings.Mode {
    var title: String {
        switch self {
        case .off: "Never"
        case .ask: "When I choose Ask Claude"
        case .auto: "Automatically"
        }
    }
}

extension ClaudeHelpSettings.Model {
    var title: String {
        switch self {
        case .haiku: "Haiku (fastest)"
        case .sonnet: "Sonnet"
        case .opus: "Opus (most capable)"
        }
    }
}

struct ClaudeSections: View {
    @Binding var claude: ClaudeHelpSettings
    var isInstalled = ClaudeCommand.find() != nil

    var body: some View {
        Section {
            Picker(selection: $claude.mode) {
                ForEach(ClaudeHelpSettings.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
            } label: {
                SettingsRowLabel(
                    symbol: "sparkles", tint: .orange, title: "Ask Claude when stuck",
                    detail: "For requests the model on this Mac can\u{2019}t work out."
                )
            }
            if claude.mode != .off {
                Picker("Model", selection: $claude.model) {
                    ForEach(ClaudeHelpSettings.Model.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if !isInstalled {
                    Label("Claude Code is not installed on this Mac.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            }
        } footer: {
            SettingsFootnote(
                "Uses the Claude Code you are signed in to on this Mac, and counts toward your Claude plan. You can also say \u{201C}ask Claude to \u{2026}\u{201D}."
            )
        }
        Section("What is sent") {
            row("text.alignleft", "Your request, the steps done so far, and the text of the front window, for each step. No pictures and no sound.")
            row("eye.slash", "Password apps, terminals, System Settings, apps you blocked, and windows with a password field or that look like banking are not sent.")
            row("lock.shield", "Sending, deleting and buying always ask you first when Claude chose the step, even if Skyfall never asks you otherwise.")
        }
    }

    private func row(_ symbol: String, _ text: String) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: {
            Image(systemName: symbol).foregroundStyle(.secondary)
        }
    }
}

/// On the card of a request the local model could not do.
struct AskClaudeRow: View {
    var ask: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("Claude may be able to. It gets the text of the front window.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button(action: ask) {
                Label("Ask Claude", systemImage: "sparkles")
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.accentColor))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Sends the text of the front window to Claude")
        }
    }
}

/// In place of the local-model badge once something was sent.
struct ClaudeBadge: View {
    var body: some View {
        Label("Asked Claude", systemImage: "sparkles")
            .font(.caption)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
            .help("The text of the front window was sent to Claude for this request.")
    }
}
