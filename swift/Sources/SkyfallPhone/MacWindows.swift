import AppKit
import ApplicationServices
import SkyfallRemote

/// The windows on the display the phone shows.
public protocol WindowSource: AnyObject, Sendable {
    /// The front one first.
    func all() -> [RemoteWindow]
    /// Bring it to the front. Returns at once.
    func raise(_ id: UInt32)
}

public final class MacWindows: WindowSource, @unchecked Sendable {
    /// Smaller ones are panels and tips, nothing to look at alone.
    private static let smallest = CGSize(width: 200, height: 120)
    private let queue = DispatchQueue(label: "skyfall.phone.windows", qos: .userInitiated)

    public init() {}

    public func all() -> [RemoteWindow] {
        Self.windows(Self.list(), in: CGDisplayBounds(CGMainDisplayID()), ownPid: getpid())
    }

    private static func list() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    }

    private static func frame(_ window: [String: Any]) -> CGRect? {
        (window[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }
    }

    static func windows(_ list: [[String: Any]], in display: CGRect, ownPid: pid_t) -> [RemoteWindow] {
        guard display.width > 0, display.height > 0 else { return [] }
        return Array(list.lazy.compactMap { window -> RemoteWindow? in
            guard window[kCGWindowLayer as String] as? Int == 0,
                window[kCGWindowAlpha as String] as? Double ?? 1 > 0,
                let pid = window[kCGWindowOwnerPID as String] as? pid_t, pid != ownPid,
                let id = window[kCGWindowNumber as String] as? UInt32,
                let frame = frame(window)
            else { return nil }
            // Only the part on this display; a window mostly on another is not here.
            let seen = frame.intersection(display)
            guard !seen.isNull, seen.width >= smallest.width, seen.height >= smallest.height,
                seen.width * seen.height * 2 >= frame.width * frame.height
            else { return nil }
            return RemoteWindow(
                id: id, app: window[kCGWindowOwnerName as String] as? String ?? "",
                title: String((window[kCGWindowName as String] as? String ?? "").prefix(80)),
                x: (seen.minX - display.minX) / display.width, y: (seen.minY - display.minY) / display.height,
                width: seen.width / display.width, height: seen.height / display.height
            )
        }.prefix(20))
    }

    public func raise(_ id: UInt32) {
        // Accessibility waits for the other app.
        queue.async {
            guard let window = Self.list().first(where: { $0[kCGWindowNumber as String] as? UInt32 == id }),
                let pid = window[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(), let frame = Self.frame(window)
            else { return }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 1)
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
            // Accessibility has no window numbers: the same place, and with the same title if there are several.
            let here = (value as? [AXUIElement] ?? []).filter { Self.isAt(frame, $0) }
            let title = window[kCGWindowName as String] as? String
            if let match = here.first(where: { Self.value($0, kAXTitleAttribute) as? String == title }) ?? here.first {
                AXUIElementPerformAction(match, kAXRaiseAction as CFString)
                AXUIElementSetAttributeValue(match, kAXMainAttribute as CFString, kCFBooleanTrue)
            }
            AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
    }

    private static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(element, 1)
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func isAt(_ frame: CGRect, _ window: AXUIElement) -> Bool {
        var origin = CGPoint.zero, size = CGSize.zero
        guard let place = value(window, kAXPositionAttribute), CFGetTypeID(place) == AXValueGetTypeID(),
            let extent = value(window, kAXSizeAttribute), CFGetTypeID(extent) == AXValueGetTypeID(),
            AXValueGetValue(place as! AXValue, .cgPoint, &origin), AXValueGetValue(extent as! AXValue, .cgSize, &size)
        else { return false }
        return abs(origin.x - frame.minX) < 3 && abs(origin.y - frame.minY) < 3
            && abs(size.width - frame.width) < 3 && abs(size.height - frame.height) < 3
    }
}
