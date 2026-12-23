import SwiftUI

@main
struct SkyfallPhoneApp: App {
    @State private var client = RemoteClient()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if client.pairing == nil { PairView(client: client) } else { ControlView(client: client) }
            }
            .preferredColorScheme(.dark)
            .modifier(PairingLinks(client: client))
        }
        .onChange(of: phase, initial: true) {
            debugLog("phase: \(phase)")
            // The Mac's screen is not sent to a phone in a pocket.
            switch phase {
            case .active: client.connect()
            case .background: client.disconnect()
            default: break
            }
        }
    }
}
