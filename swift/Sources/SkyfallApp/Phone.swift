import AppKit
import CoreImage.CIFilterBuiltins
import SkyfallPhone
import SwiftUI

// ---------------------------------------------------------------------------
// Settings › iPhone: pair a phone that shows this screen and sends requests.
// ---------------------------------------------------------------------------

@MainActor
final class PhoneModel: ObservableObject {
    private static let onKey = "skyfall.phone"
    private static let unlockedKey = "skyfall.phone.unlocked"

    let server: PhoneServer
    @Published private(set) var state = PhoneServer.State()
    @Published var isOn = UserDefaults.standard.bool(forKey: onKey) {
        didSet {
            UserDefaults.standard.set(isOn, forKey: Self.onKey)
            apply()
        }
    }

    /// No screen saver and no display sleep, which lock the Mac, so that the
    /// phone can connect at any time. Locking by hand still works.
    @Published var staysUnlocked = UserDefaults.standard.bool(forKey: unlockedKey) {
        didSet {
            UserDefaults.standard.set(staysUnlocked, forKey: Self.unlockedKey)
            updateAwake()
        }
    }
    private var awake: (any NSObjectProtocol)?

    init() {
        server = PhoneServer()
    }

    func start() {
        server.observe { [weak self] state in
            Task { @MainActor in
                self?.state = state
                self?.updateAwake()
            }
        }
        if isOn { apply() }
    }

    /// Only for a phone that can really connect.
    private func updateAwake() {
        let wanted = isOn && staysUnlocked && state.isListening && state.record?.isPaired == true
        if wanted, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled], reason: "Stays unlocked for the iPhone"
            )
        } else if !wanted, let held = awake {
            ProcessInfo.processInfo.endActivity(held)
            awake = nil
        }
    }

    private func apply() {
        guard isOn else { return server.stop() }
        if server.current.record == nil { server.newPairing() } else { server.start() }
    }
}

struct PhoneSections: View {
    @ObservedObject var model: PhoneModel
    @State private var copied = false

    var body: some View {
        Section {
            Toggle(isOn: $model.isOn) {
                SettingsRowLabel(
                    symbol: "iphone", tint: .blue, title: "Control Skyfall from your iPhone",
                    detail: "See this screen on your iPhone, and say or type what to do."
                )
            }
            if model.isOn { status }
        }
        if model.isOn, let record = model.state.record {
            if record.isPaired {
                Section {
                    LabeledContent(record.phoneName ?? "iPhone") {
                        Button("Pair Another…") { model.server.newPairing() }
                        Button("Unpair", role: .destructive) {
                            model.isOn = false
                            model.server.unpair()
                        }
                    }
                    Toggle(isOn: $model.staysUnlocked) {
                        SettingsRowLabel(
                            symbol: "lock.open", tint: .orange, title: "Don’t lock when idle",
                            detail: "Your iPhone can connect at any time. The display stays on, and anyone at this Mac can use it. To lock it yourself, press Control-Command-Q."
                        )
                    }
                } footer: { footnote }
            } else {
                Section {
                    code(record.pairing.url)
                } header: {
                    Text("Scan with the Skyfall app on your iPhone")
                } footer: { footnote }
            }
        }
    }

    private var status: some View {
        let (color, text): (Color, String) = if let problem = model.state.problem {
            (.red, problem)
        } else if model.state.isConnected {
            (.blue, "\(model.state.record?.phoneName ?? "Your iPhone") is connected and sees this screen")
        } else if model.state.record?.isPaired == true {
            (.green, "Ready. Your iPhone can connect while Skyfall runs and the Mac is awake.")
        } else {
            (.orange, "Waiting for your iPhone. The code works for 10 minutes.")
        }
        return HStack(spacing: 8) {
            Circle().fill(color).frame(width: 8, height: 8).padding(.horizontal, 9)
            Text(text).font(.callout).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var footnote: some View {
        let away = MacAddresses.current().contains(where: MacAddresses.isTailscale)
            ? "Tailscale is on, so this also works away from home."
            : "Works on the same Wi-Fi. For use away from home, turn on Tailscale on both devices."
        return SettingsFootnote(
            "The connection is encrypted and goes straight to this Mac. Using the mouse and keyboard, allowing an app and risky steps take Face ID or the passcode on the iPhone. \(away)",
            symbol: "lock.shield"
        )
    }

    private func code(_ url: URL) -> some View {
        VStack(spacing: 10) {
            if let image = Self.qrCode(url.absoluteString) {
                Image(nsImage: image).interpolation(.none).resizable()
                    .frame(width: 220, height: 220)
                    .padding(10)
                    .background(.white, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityLabel("Pairing code")
            }
            HStack {
                Button("New Code") { model.server.newPairing() }
                Button(copied ? "Copied" : "Copy Link") {
                    // Clipboard managers leave out what is marked as concealed.
                    let board = NSPasteboard.general
                    board.clearContents()
                    board.setString(url.absoluteString, forType: .string)
                    board.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
                    copied = true
                }
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
    }

    static func qrCode(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let image = NSImage(size: output.extent.size)
        image.addRepresentation(NSCIImageRep(ciImage: output))
        return image
    }
}
