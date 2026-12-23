import AVFoundation
import SkyfallRemote
import SwiftUI
import VisionKit

/// First run: scan the code the Mac shows.
struct PairView: View {
    let client: RemoteClient
    @State private var isScanning = false
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 28) {
            Spacer()
            Image(systemName: "macbook.and.iphone")
                .font(.system(size: 76, weight: .light))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(spacing: 10) {
                Text("Your Mac, by voice").font(.largeTitle.bold())
                Text("See its screen here, then say or type what to do.")
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 14) {
                Label("Open Skyfall on your Mac", systemImage: "1.circle.fill")
                Label("Go to Settings \u{203A} iPhone and turn it on", systemImage: "2.circle.fill")
                Label("Scan the code it shows", systemImage: "3.circle.fill")
            }
            .symbolRenderingMode(.hierarchical)
            .padding(20)
            .glassCard()
            Spacer()
            VStack(spacing: 14) {
                Button(action: scan) { Text("Scan Code").frame(maxWidth: .infinity) }
                    .buttonStyle(.glassProminent)
                    .controlSize(.extraLarge)
                PasteButton(payloadType: String.self) { texts in
                    guard let text = texts.first else { return }
                    Task { @MainActor in use(text) }
                }
                .buttonBorderShape(.capsule)
            }
        }
        .padding(24)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
        .background { Backdrop() }
        .sheet(isPresented: $isScanning) {
            CodeScanner { text in
                isScanning = false
                use(text)
            }
            .ignoresSafeArea()
        }
        .alert("Can\u{2019}t pair", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") {}
        } message: { Text(problem ?? "") }
    }

    private func scan() {
        Task {
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                problem = "Allow the camera for Skyfall in the Settings app, or paste the link from your Mac."
                return
            }
            guard DataScannerViewController.isSupported, DataScannerViewController.isAvailable else {
                problem = "This device can\u{2019}t scan codes. Copy the link on your Mac and paste it here."
                return
            }
            isScanning = true
        }
    }

    private func use(_ text: String) {
        guard let pairing = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap(Pairing.init(url:)) else {
            problem = "That is not a Skyfall pairing code."
            return
        }
        client.pair(pairing)
    }
}

/// A pairing link opened from elsewhere (the Camera app, a message) asks first.
struct PairingLinks: ViewModifier {
    let client: RemoteClient
    @State private var asked: Pairing?

    func body(content: Content) -> some View {
        content
            .onOpenURL { asked = Pairing(url: $0) }
            .alert(
                "Pair with \(asked?.macName ?? "this Mac")?",
                isPresented: Binding(get: { asked != nil }, set: { if !$0 { asked = nil } }), presenting: asked
            ) { pairing in
                Button("Pair") { client.pair(pairing) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("What you say and type goes to that Mac. Only pair with your own.")
            }
    }
}

private struct CodeScanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(found) }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        private var found: ((String) -> Void)?
        init(_ found: @escaping (String) -> Void) { self.found = found }

        func dataScanner(_ scanner: DataScannerViewController, didAdd added: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in added {
                guard let text = code.payloadStringValue, Pairing(url: URL(string: text) ?? URL(filePath: "/")) != nil else { continue }
                scanner.stopScanning()
                found?(text)
                found = nil
                return
            }
        }
    }
}
