import AVFoundation
import Observation
import SkyfallRemote
import UIKit

/// The layer the Mac's screen is drawn in. It outlives the views that show it,
/// so the picture stays when the layout changes.
@MainActor @Observable
final class VideoScreen {
    @ObservationIgnored let layer = PictureLayer()
    /// In pixels; nil before the first picture.
    private(set) var size: CGSize?
    @ObservationIgnored private var format: CMVideoFormatDescription?

    init() { layer.video.videoGravity = .resize }

    /// False when the Mac has to send a complete picture first.
    func show(_ packet: VideoPacket) -> Bool {
        let renderer = layer.video.sampleBufferRenderer
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
            format = nil
        }
        if let new = packet.format() {
            format = new
            let dimensions = CMVideoFormatDescriptionGetDimensions(new)
            let newSize = CGSize(width: Int(dimensions.width), height: Int(dimensions.height))
            if size != newSize { size = newSize }
        }
        guard let format, let sample = packet.sampleBuffer(format) else { return false }
        renderer.enqueue(sample)
        return true
    }

    /// The next connection begins with a complete picture.
    func reset() { format = nil }

    func clear() {
        reset()
        layer.video.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        size = nil
    }

    #if DEBUG
    func show(_ image: UIImage) {
        layer.contents = image.cgImage
        size = image.size
    }
    #endif
}

final class PictureLayer: CALayer {
    let video = AVSampleBufferDisplayLayer()

    override init() {
        super.init()
        addSublayer(video)
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { nil }

    override func layoutSublayers() {
        super.layoutSublayers()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        video.frame = bounds
        CATransaction.commit()
    }
}
