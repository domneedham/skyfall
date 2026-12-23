import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit
import SkyfallRemote
import VideoToolbox

/// Pictures of the screen for one phone.
public protocol VideoFeed: AnyObject, Sendable {
    /// `onEnd` comes at most once, when it stops by itself.
    func start(maxWidth: Int, onPacket: @escaping @Sendable (VideoPacket) -> Void, onEnd: @escaping @Sendable (String) -> Void)
    func acknowledge(_ id: UInt32)
    func restart()
    func stop()
}

/// Encodes pictures and holds back while the phone is behind.
final class VideoEncoder: @unchecked Sendable {
    /// Packets on their way. More would be delay, not smoothness.
    static let ahead = 4

    let queue = DispatchQueue(label: "skyfall.phone.video", qos: .userInteractive)
    private let onPacket: @Sendable (VideoPacket) -> Void
    // Only touched on `queue`.
    private var session: VTCompressionSession?
    private var nextID = UInt32.random(in: 0...(.max / 2))
    private var inFlight: Set<UInt32> = []
    /// The newest picture, not encoded yet.
    private var waiting: CVPixelBuffer?
    private var last: CVPixelBuffer?
    private var needsKeyframe = true
    private var clock: Int64 = 0
    /// Counts up with each new picture, for the sharpening of a still one.
    private var generation = 0

    init(onPacket: @escaping @Sendable (VideoPacket) -> Void) { self.onPacket = onPacket }

    deinit { if let session { VTCompressionSessionInvalidate(session) } }

    /// On `queue`.
    func add(_ picture: CVPixelBuffer) {
        dispatchPrecondition(condition: .onQueue(queue))
        waiting = picture
        generation += 1
        pump()
        sharpen(generation, times: 3)
    }

    func acknowledge(_ id: UInt32) {
        queue.async { [self] in
            // All that was sent before it has arrived too.
            inFlight = inFlight.filter { $0 > id }
            pump()
        }
    }

    func restart() {
        queue.async { [self] in
            needsKeyframe = true
            inFlight = []
            waiting = waiting ?? last
            pump()
        }
    }

    func stop() {
        queue.async { [self] in
            if let session { VTCompressionSessionInvalidate(session) }
            session = nil
            waiting = nil
            last = nil
            generation += 1
        }
    }

    /// No new pictures come from a screen that stands still. The last one was
    /// encoded in a hurry; sent again, its text gets sharp.
    private func sharpen(_ mine: Int, times: Int) {
        guard times > 0 else { return }
        queue.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
            guard let self, generation == mine else { return }
            waiting = waiting ?? last
            pump()
            sharpen(mine, times: times - 1)
        }
    }

    private func pump() {
        guard inFlight.count < Self.ahead, let picture = waiting, let session = session(for: picture) else { return }
        waiting = nil
        last = picture
        let id = nextID
        nextID += 1
        clock += 1
        inFlight.insert(id)
        let options = needsKeyframe ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        needsKeyframe = false
        let status = VTCompressionSessionEncodeFrame(
            session, imageBuffer: picture, presentationTimeStamp: CMTime(value: clock, timescale: 30), duration: .invalid,
            frameProperties: options, infoFlagsOut: nil
        ) { [weak self] status, _, sample in
            guard let self else { return }
            guard status == noErr, let sample, let packet = Self.packet(id, sample) else {
                queue.async { self.failed(id) }
                return
            }
            onPacket(packet)
        }
        if status != noErr { failed(id) }
    }

    /// What follows would refer to a picture the phone never got.
    private func failed(_ id: UInt32) {
        inFlight.remove(id)
        needsKeyframe = true
    }

    private func session(for picture: CVPixelBuffer) -> VTCompressionSession? {
        if let session { return session }
        let width = CVPixelBufferGetWidth(picture), height = CVPixelBufferGetHeight(picture)
        var new: VTCompressionSession?
        guard VTCompressionSessionCreate(
            allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &new
        ) == noErr, let new else { return nil }
        let settings: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_HEVC_Main_AutoLevel,
            kVTCompressionPropertyKey_ExpectedFrameRate: 30,
            // Bits for the text on a screen: about 9 Mbit/s at 1920 × 800.
            kVTCompressionPropertyKey_AverageBitRate: min(max(width * height * 6, 4_000_000), 30_000_000),
            kVTCompressionPropertyKey_MaxKeyFrameInterval: 3600,
        ]
        for (key, value) in settings { VTSessionSetProperty(new, key: key, value: value as CFTypeRef) }
        VTCompressionSessionPrepareToEncodeFrames(new)
        session = new
        return new
    }

    private static func packet(_ id: UInt32, _ sample: CMSampleBuffer) -> VideoPacket? {
        guard let block = CMSampleBufferGetDataBuffer(sample), let body = try? block.dataBytes(), !body.isEmpty else { return nil }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let isKeyframe = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        var sets: [Data] = []
        if isKeyframe {
            guard let format = CMSampleBufferGetFormatDescription(sample) else { return nil }
            var count = 0
            CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil
            )
            for index in 0..<count {
                var bytes: UnsafePointer<UInt8>?, size = 0
                guard CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                    format, parameterSetIndex: index, parameterSetPointerOut: &bytes, parameterSetSizeOut: &size,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
                ) == noErr, let bytes else { return nil }
                sets.append(Data(bytes: bytes, count: size))
            }
            guard !sets.isEmpty else { return nil }
        }
        return VideoPacket(id: id, parameterSets: sets, body: body)
    }
}

/// The main display, live.
public final class ScreenVideo: NSObject, VideoFeed, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let lock = NSLock()
    // Behind `lock`.
    private var stream: SCStream?
    private var encoder: VideoEncoder?
    private var isStopped = false
    private var onEnd: (@Sendable (String) -> Void)?

    public func start(
        maxWidth: Int, onPacket: @escaping @Sendable (VideoPacket) -> Void, onEnd: @escaping @Sendable (String) -> Void
    ) {
        let encoder = VideoEncoder(onPacket: onPacket)
        lock.withLock {
            self.encoder = encoder
            self.onEnd = onEnd
        }
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else {
                    return end("The Mac has no display to show.")
                }
                let filter = SCContentFilter(display: display, excludingWindows: [])
                let native = filter.contentRect.width * CGFloat(filter.pointPixelScale)
                let width = min(CGFloat(maxWidth), native)
                let configuration = SCStreamConfiguration()
                // The encoder wants even numbers.
                configuration.width = Int(width / 2) * 2
                configuration.height = Int((width * filter.contentRect.height / filter.contentRect.width) / 2) * 2
                configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
                configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                configuration.queueDepth = 6
                configuration.showsCursor = true
                let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
                try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: encoder.queue)
                try await stream.startCapture()
                let isLate = lock.withLock { () -> Bool in
                    if !isStopped { self.stream = stream }
                    return isStopped
                }
                if isLate { try? await stream.stopCapture() }
            } catch {
                end((error as NSError).code == SCStreamError.userDeclined.rawValue
                    ? "Skyfall needs the Screen Recording permission on the Mac."
                    : "The Mac can\u{2019}t show its screen: \(error.localizedDescription)")
            }
        }
    }

    public func acknowledge(_ id: UInt32) { lock.withLock { encoder }?.acknowledge(id) }
    public func restart() { lock.withLock { encoder }?.restart() }

    public func stop() {
        let (stream, encoder) = lock.withLock { () -> (SCStream?, VideoEncoder?) in
            defer {
                self.stream = nil
                self.encoder = nil
                onEnd = nil
                isStopped = true
            }
            return (self.stream, self.encoder)
        }
        encoder?.stop()
        if let stream { Task { try? await stream.stopCapture() } }
    }

    private func end(_ why: String) {
        let tell = lock.withLock { onEnd }
        stop()
        tell?(why)
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid, let picture = sample.imageBuffer,
            let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
            let status = (info[.status] as? Int).flatMap(SCFrameStatus.init), status == .complete
        else { return }
        lock.withLock { encoder }?.add(picture)
    }

    public func stream(_ stream: SCStream, didStopWithError error: any Error) {
        end("The picture stopped: \(error.localizedDescription)")
    }

    public static var screenIsLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }
}
