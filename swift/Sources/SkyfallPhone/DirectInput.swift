import ApplicationServices
import CoreGraphics
import Foundation
import SkyfallCore
import SkyfallRemote
import SkyfallSession

/// Mouse and keyboard, moved by the person on the phone.
public protocol DirectInput: AnyObject, Sendable {
    /// Why nothing can be clicked; nil when it can.
    var problem: String? { get }
    func pointer(_ action: PointerAction)
    func type(_ text: String)
    func press(_ key: RemoteKey)
    /// Let go of a button that is still down.
    func release()
}

/// Events carry Skyfall's tag, so they never pass for a click at the Mac:
/// they cannot press Confirm or Allow on Skyfall's own card.
public final class MacInput: DirectInput, @unchecked Sendable {
    private let queue = DispatchQueue(label: "skyfall.phone.input", qos: .userInteractive)
    private let poster = CGEventPoster()
    private let source = CGEventSource(stateID: .combinedSessionState)
    /// Only on `queue`.
    private var held: CGPoint?

    public init() {}

    public var problem: String? {
        AXIsProcessTrusted() ? nil : "Skyfall needs the Accessibility permission on the Mac."
    }

    public func pointer(_ action: PointerAction) {
        queue.async { [self] in
            switch action {
            case .click(let x, let y, let count):
                let point = place(x, y)
                poster.mouseMove(to: point)
                usleep(12_000)
                let count = Int64(min(max(count, 1), 3))
                post(.leftMouseDown, point, .left, count)
                usleep(12_000)
                post(.leftMouseUp, point, .left, count)
            case .rightClick(let x, let y):
                let point = place(x, y)
                poster.mouseMove(to: point)
                usleep(12_000)
                post(.rightMouseDown, point, .right, 1)
                usleep(12_000)
                post(.rightMouseUp, point, .right, 1)
            case .down(let x, let y):
                letGo()
                let point = place(x, y)
                poster.mouseMove(to: point)
                usleep(12_000)
                post(.leftMouseDown, point, .left, 1)
                held = point
            case .drag(let x, let y):
                guard held != nil else { return }
                held = place(x, y)
                post(.leftMouseDragged, place(x, y), .left, 1)
            case .up(let x, let y):
                guard held != nil else { return }
                held = place(x, y)
                letGo()
            case .scroll(let x, let y, let dx, let dy):
                let height = CGDisplayBounds(CGMainDisplayID()).height
                func pixels(_ part: Double) -> Int32 { Int32(min(max(part.finite, -2), 2) * height) }
                let event = CGEvent(
                    scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: pixels(dy), wheel2: pixels(dx), wheel3: 0
                )
                // The window under the finger, wherever the cursor is.
                event?.location = place(x, y)
                send(event)
            }
        }
    }

    public func type(_ text: String) { queue.async { [self] in poster.postText(text) } }

    public func press(_ key: RemoteKey) {
        queue.async { [self] in
            let combo = KeyCombo(modifiers: key.modifiers, key: key.key)
            poster.keyDown(combo)
            usleep(8_000)
            poster.keyUp(combo)
        }
    }

    public func release() { queue.async { [self] in letGo() } }

    private func letGo() {
        guard let point = held else { return }
        held = nil
        post(.leftMouseUp, point, .left, 1)
    }

    /// Always on the main display, which is the one the phone shows.
    private func place(_ x: Double, _ y: Double) -> CGPoint {
        Self.place(x, y, in: CGDisplayBounds(CGMainDisplayID()))
    }

    static func place(_ x: Double, _ y: Double, in bounds: CGRect) -> CGPoint {
        CGPoint(
            x: min(bounds.minX + min(max(x.finite, 0), 1) * bounds.width, bounds.maxX - 1),
            y: min(bounds.minY + min(max(y.finite, 0), 1) * bounds.height, bounds.maxY - 1)
        )
    }

    private func post(_ type: CGEventType, _ point: CGPoint, _ button: CGMouseButton, _ count: Int64) {
        let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
        event?.setIntegerValueField(.mouseEventClickState, value: count)
        send(event)
    }

    private func send(_ event: CGEvent?) {
        event?.setIntegerValueField(.eventSourceUserData, value: SKYFALL_EVENT_TAG)
        event?.post(tap: .cghidEventTap)
    }
}

extension Double {
    fileprivate var finite: Double { isFinite ? self : 0 }
}
