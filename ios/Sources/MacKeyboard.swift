import SkyfallRemote
import SwiftUI
import UIKit

/// The phone's keyboard, typing on the Mac: every key goes over at once.
struct MacKeyboard: UIViewRepresentable {
    @Binding var isOn: Bool
    let send: (PhoneMessage) -> Void

    func makeUIView(context: Context) -> KeyCatcher { KeyCatcher() }

    func updateUIView(_ view: KeyCatcher, context: Context) {
        view.send = send
        view.ended = { if isOn { isOn = false } }
        if isOn, !view.isFirstResponder {
            // Not within the update: it changes the layout.
            Task { @MainActor in view.becomeFirstResponder() }
        } else if !isOn, view.isFirstResponder {
            Task { @MainActor in view.resignFirstResponder() }
        }
    }
}

@MainActor @Observable
final class HeldModifiers {
    var names: Set<String> = []
}

final class KeyCatcher: UIView, UIKeyInput {
    var send: (PhoneMessage) -> Void = { _ in }
    var ended: () -> Void = {}
    private let held = HeldModifiers()

    // What is typed is for the Mac: nothing here may change or learn it.
    var autocorrectionType = UITextAutocorrectionType.no
    var autocapitalizationType = UITextAutocapitalizationType.none
    var spellCheckingType = UITextSpellCheckingType.no
    var smartQuotesType = UITextSmartQuotesType.no
    var smartDashesType = UITextSmartDashesType.no
    var smartInsertDeleteType = UITextSmartInsertDeleteType.no
    var keyboardAppearance = UIKeyboardAppearance.dark

    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true }

    private lazy var bar: UIView = {
        let host = UIHostingController(rootView: KeyBar(
            held: held, press: { [weak self] in self?.press($0) }, done: { [weak self] in self?.resignFirstResponder() }
        ))
        host.view.frame = CGRect(x: 0, y: 0, width: 0, height: 52)
        host.view.autoresizingMask = .flexibleWidth
        host.view.backgroundColor = .clear
        return host.view
    }()
    override var inputAccessoryView: UIView? { bar }

    @discardableResult
    override func resignFirstResponder() -> Bool {
        let done = super.resignFirstResponder()
        held.names = []
        ended()
        return done
    }

    func insertText(_ text: String) {
        if text == "\n" { return press("return") }
        if !held.names.isEmpty, text.count == 1 { return press(text == " " ? "space" : text.lowercased()) }
        send(.type(text: text))
    }

    func deleteBackward() { press("delete") }

    private func press(_ key: String) {
        send(.press(RemoteKey(key, held.names.sorted())))
        held.names = []
    }
}

private struct KeyBar: View {
    let held: HeldModifiers
    let press: (String) -> Void
    let done: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    key("esc", "Escape") { press("escape") }
                    key("tab", "Tab") { press("tab") }
                    modifier("\u{2318}", "command")
                    modifier("\u{21E7}", "shift")
                    modifier("\u{2325}", "option")
                    modifier("\u{2303}", "control")
                    symbol("arrow.left", "Left") { press("left") }
                    symbol("arrow.down", "Down") { press("down") }
                    symbol("arrow.up", "Up") { press("up") }
                    symbol("arrow.right", "Right") { press("right") }
                }
                .padding(.horizontal, 8)
            }
            .scrollIndicators(.hidden)
            symbol("keyboard.chevron.compact.down", "Hide Keyboard", done).padding(.trailing, 8)
        }
        .frame(height: 52)
        .environment(\.colorScheme, .dark)
    }

    private func modifier(_ sign: String, _ name: String) -> some View {
        let isOn = held.names.contains(name)
        return Button { if isOn { held.names.remove(name) } else { held.names.insert(name) } } label: { cap(Text(sign), isOn) }
            .accessibilityLabel(name.capitalized)
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func key(_ title: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { cap(Text(title), false) }.accessibilityLabel(label)
    }

    private func symbol(_ name: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { cap(Image(systemName: name), false) }.accessibilityLabel(label)
    }

    private func cap(_ content: some View, _ isOn: Bool) -> some View {
        content
            .font(.callout.weight(.medium))
            .foregroundStyle(.white)
            .frame(minWidth: 40, minHeight: 38)
            .padding(.horizontal, 3)
            .contentShape(.capsule)
            .glassEffect(.regular.tint(isOn ? .accentColor : nil).interactive(), in: .capsule)
    }
}
