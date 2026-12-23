import CoreMedia
import Foundation

/// One HEVC picture on the wire. A keyframe carries what a decoder needs to
/// begin, so the phone can start at any of them.
public struct VideoPacket: Equatable, Sendable {
    public var id: UInt32
    /// VPS, SPS and PPS; empty when this is not a keyframe.
    public var parameterSets: [Data]
    /// Units with a 4-byte length each, as VideoToolbox makes them.
    public var body: Data

    public var isKeyframe: Bool { !parameterSets.isEmpty }

    public init(id: UInt32, parameterSets: [Data], body: Data) {
        self.id = id
        self.parameterSets = parameterSets
        self.body = body
    }

    /// Id (4 bytes), number of sets (1), each set with its length (2), body.
    public var data: Data {
        var data = Data(capacity: body.count + 256)
        withUnsafeBytes(of: id.bigEndian) { data.append(contentsOf: $0) }
        data.append(UInt8(parameterSets.count))
        for set in parameterSets {
            withUnsafeBytes(of: UInt16(set.count).bigEndian) { data.append(contentsOf: $0) }
            data.append(set)
        }
        data.append(body)
        return data
    }

    public init?(data: Data) {
        var rest = data[...]
        func take(_ count: Int) -> Data? {
            guard rest.count >= count else { return nil }
            defer { rest = rest.dropFirst(count) }
            return Data(rest.prefix(count))
        }
        func number(_ bytes: Data) -> Int { bytes.reduce(0) { $0 << 8 | Int($1) } }
        guard let id = take(4), let count = take(1)?.first, count <= 16 else { return nil }
        var sets: [Data] = []
        for _ in 0..<count {
            guard let length = take(2), let set = take(number(length)), !set.isEmpty else { return nil }
            sets.append(set)
        }
        guard !rest.isEmpty else { return nil }
        self.init(id: UInt32(number(id)), parameterSets: sets, body: Data(rest))
    }

    public func format() -> CMVideoFormatDescription? {
        guard isKeyframe else { return nil }
        var format: CMVideoFormatDescription?
        let sets = parameterSets.map { $0 as NSData }
        let status = withExtendedLifetime(sets) {
            CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: nil, parameterSetCount: sets.count,
                parameterSetPointers: sets.map { $0.bytes.assumingMemoryBound(to: UInt8.self) },
                parameterSetSizes: sets.map(\.length), nalUnitHeaderLength: 4, extensions: nil,
                formatDescriptionOut: &format
            )
        }
        return status == noErr ? format : nil
    }

    /// For a display layer: shown as soon as it is decoded.
    public func sampleBuffer(_ format: CMVideoFormatDescription) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: body.count, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: body.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        ) == noErr, let block else { return nil }
        let copied = body.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: body.count)
        }
        guard copied == noErr else { return nil }
        var sample: CMSampleBuffer?
        var size = body.count
        var timing = CMSampleTimingInfo(
            duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid
        )
        guard CMSampleBufferCreateReady(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1,
            sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample
        ) == noErr, let sample else { return nil }
        if let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(list) > 0 {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(list, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return sample
    }
}
