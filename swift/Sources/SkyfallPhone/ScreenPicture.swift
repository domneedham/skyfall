import CoreGraphics
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Pictures of the main display for the phone.
public actor ScreenPicture {
    private var filter: SCContentFilter?
    private var filterAt = Date.distantPast

    public init() {}

    /// A JPEG; nil without the Screen Recording permission.
    public func jpeg(maxWidth: Int) async -> Data? {
        // Asking for the content each time takes longer than the picture.
        if filter == nil || Date().timeIntervalSince(filterAt) > 10 {
            filter = nil
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first
            else { return nil }
            filter = SCContentFilter(display: display, excludingWindows: [])
            filterAt = Date()
        }
        guard let filter else { return nil }
        let native = filter.contentRect.width * CGFloat(filter.pointPixelScale)
        let width = min(CGFloat(maxWidth), native)
        let configuration = SCStreamConfiguration()
        configuration.width = Int(width)
        configuration.height = Int((width * filter.contentRect.height / filter.contentRect.width).rounded())
        configuration.showsCursor = true
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        else {
            self.filter = nil
            return nil
        }
        return Self.encode(image)
    }

    static func encode(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.55] as CFDictionary)
        return CGImageDestinationFinalize(out) ? data as Data : nil
    }

    public static var screenIsLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }
}
