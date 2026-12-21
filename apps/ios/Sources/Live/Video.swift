import BluetoothMessaging
import CoreMedia
import VideoToolbox

/// Live video is H.264 Baseline without B-frames, 240 x 320 upright, 10 frames a second, sent in Annex B form:
/// every unit follows a start code. VideoToolbox puts a length in front of each unit instead.
enum AnnexB {
    static let start = Data([0, 0, 0, 1])

    static func units(_ d: Data) -> [Data] {
        let b = [UInt8](d)
        var out: [Data] = [], begin: Int?, i = 0
        while i + 2 < b.count {
            guard b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 else { i += 1; continue }
            if let s = begin { out.append(trim(b[s..<i])) }
            begin = i + 3
            i += 3
        }
        if let s = begin { out.append(trim(b[s...])) }
        return out.filter { !$0.isEmpty }
    }
    /// A start code may have four bytes, so the zero before it belongs to nobody.
    private static func trim(_ b: ArraySlice<UInt8>) -> Data { Data(b.prefix(upTo: (b.lastIndex { $0 != 0 } ?? b.startIndex - 1) + 1)) }
    static func type(_ unit: Data) -> UInt8 { (unit.first ?? 0) & 31 } // 1 picture, 5 key picture, 7 and 8 parameter sets

    /// Whether a packet begins a key frame rather than continuing one.
    static func beginsKeyFrame(_ d: Data) -> Bool { units(d.prefix(8)).first.map { [7, 9].contains(type($0)) } ?? false && d.starts(with: [0, 0]) }
}

final class VideoEncoder {
    static let width = 240, height = 320, fps = 10
    private var session: VTCompressionSession?
    var bitRate: Int { didSet { if bitRate != oldValue { applyRate() } } }

    init(bitRate: Int) {
        self.bitRate = bitRate
        // Made for calls: key frames stay near 1 KB, where the normal rate control lets them grow to 10 KB on a noisy picture.
        for spec in [[kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true] as CFDictionary, nil] where session == nil {
            VTCompressionSessionCreate(allocator: nil, width: Int32(Self.width), height: Int32(Self.height), codecType: kCMVideoCodecType_H264,
                                       encoderSpecification: spec, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                       outputCallback: nil, refcon: nil, compressionSessionOut: &session)
        }
        for (k, v) in [(kVTCompressionPropertyKey_RealTime, true), (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_Baseline_AutoLevel),
                       (kVTCompressionPropertyKey_AllowFrameReordering, false), (kVTCompressionPropertyKey_ExpectedFrameRate, Self.fps),
                       (kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 4), (kVTCompressionPropertyKey_MaxKeyFrameInterval, 4 * Self.fps)] as [(CFString, Any)] {
            session.map { _ = VTSessionSetProperty($0, key: k, value: v as CFTypeRef) }
        }
        applyRate()
    }
    deinit { session.map(VTCompressionSessionInvalidate) }

    private func applyRate() {
        guard let session else { return }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitRate as CFNumber)
        // No second may carry more than one and a half times its share: the radio has no room for bursts.
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: [bitRate * 3 / 16, 1] as CFArray)
    }
    /// `done` gets one access unit, or nil if there is none, on a thread of VideoToolbox. False if it will not be called.
    func encode(_ image: CVPixelBuffer, at time: CMTime, key: Bool, done: @escaping (Data?, Bool) -> Void) -> Bool {
        guard let session else { return false }
        let options = key ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        return VTCompressionSessionEncodeFrame(session, imageBuffer: image, presentationTimeStamp: time, duration: .invalid, frameProperties: options,
                                        infoFlagsOut: nil) { status, _, sample in
            if status == noErr, let sample, let (data, key) = Self.annexB(sample) { done(data, key) } else { done(nil, false) }
        } == noErr
    }
    private static func annexB(_ s: CMSampleBuffer) -> (Data, Bool)? {
        guard let block = s.dataBuffer, let bytes = try? block.dataBytes() else { return nil }
        let notes = CMSampleBufferGetSampleAttachmentsArray(s, createIfNecessary: false) as? [[CFString: Any]]
        let key = !(notes?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        var out = Data()
        if key, let f = s.formatDescription {
            for p in f.parameterSets { out += AnnexB.start + p }
        }
        var i = bytes.startIndex
        while i + 4 <= bytes.endIndex {
            let n = bytes[i..<i + 4].reduce(0) { $0 << 8 | Int($1) }
            guard i + 4 + n <= bytes.endIndex else { break }
            out += AnnexB.start + bytes[i + 4..<i + 4 + n]
            i += 4 + n
        }
        return (out, key)
    }
}

final class VideoDecoder {
    private var session: VTDecompressionSession?, format: CMFormatDescription?

    /// Decode one access unit. False if it cannot be used, e.g. because the key frame before it is missing.
    func decode(_ accessUnit: Data, done: @escaping (CVPixelBuffer) -> Void) -> Bool {
        let units = AnnexB.units(accessUnit)
        if let sps = units.first(where: { AnnexB.type($0) == 7 }), let pps = units.first(where: { AnnexB.type($0) == 8 }),
           let f = try? CMVideoFormatDescription(h264ParameterSets: [sps, pps]) { use(f) }
        guard let session, let format else { return false }
        let pictures = units.filter { [1, 5].contains(AnnexB.type($0)) }.reduce(into: Data()) { d, u in
            withUnsafeBytes(of: UInt32(u.count).bigEndian) { d.append(contentsOf: $0) }
            d.append(u)
        }
        guard !pictures.isEmpty, let block = try? CMBlockBuffer(length: pictures.count), (try? pictures.withUnsafeBytes { try block.replaceDataBytes(with: $0) }) != nil,
              let sample = try? CMSampleBuffer(dataBuffer: block, formatDescription: format, numSamples: 1, sampleTimings: [], sampleSizes: [pictures.count]) else { return false }
        let s = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
            if status == noErr, let image { done(image) }
        }
        if s != noErr { close() } // e.g. iOS took the decoder away in the background: start again at the next key frame
        return s == noErr
    }
    deinit { close() }
    private func close() { session.map(VTDecompressionSessionInvalidate); session = nil; format = nil }
    private func use(_ f: CMVideoFormatDescription) {
        if let format, let session, CMFormatDescriptionEqual(f, otherFormatDescription: format) || VTDecompressionSessionCanAcceptFormatDescription(session, formatDescription: f) {
            self.format = f
            return
        }
        close()
        let attributes = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange] as CFDictionary
        if VTDecompressionSessionCreate(allocator: nil, formatDescription: f, decoderSpecification: nil, imageBufferAttributes: attributes,
                                        outputCallback: nil, decompressionSessionOut: &session) == noErr { format = f }
    }
}

/// Cuts frames into packets and fits them to what the radio takes. Not thread-safe.
final class VideoSender {
    static let rates = 24_000...120_000
    let stream = UInt16.random(in: 0...UInt16.max)
    private(set) var bitRate = 60_000
    private(set) var needsKey = true
    private(set) var skipped = 0
    private let send: (StreamPacket) throws -> Void
    private var sequence: UInt16 = 0, rest: [StreamPacket] = []
    private var began = Date(), calmSince = Date(), keyAsked = Date.distantPast

    init(send: @escaping (StreamPacket) throws -> Void) { self.send = send }

    /// The last frame is still going out: do not encode another one, and call `pump` in a moment.
    var busy: Bool { !rest.isEmpty }

    /// The other side lost a frame. Key frames are large, so not more than one every half second.
    func keyRequested(now: Date = Date()) {
        if rest.first?.flags.contains(.keyFrame) == true { return } // one is on its way
        if now.timeIntervalSince(keyAsked) > 0.5 { keyAsked = now; needsKey = true }
    }
    func add(_ frame: Data, key: Bool, now: Date = Date()) {
        if busy || needsKey && !key || frame.isEmpty { return }
        if key { needsKey = false }
        for i in stride(from: 0, to: frame.count, by: StreamPacket.maxData) {
            var flags: StreamPacket.Flags = key ? .keyFrame : []
            if i + StreamPacket.maxData < frame.count { flags.insert(.more) }
            if sequence == 0 { flags.insert(.start) }
            rest.append(StreamPacket(codec: .h264, flags: flags, stream: stream, sequence: sequence, data: Data(frame.dropFirst(i).prefix(StreamPacket.maxData))))
            sequence &+= 1
        }
        began = now
        pump(now: now)
    }
    /// A key frame is larger than the queue for the radio, so it goes out in portions. A frame that takes longer than
    /// 0.3 seconds means that the picture is too rich for this connection, and after one second we give it up.
    func pump(now: Date = Date()) {
        let late = now.timeIntervalSince(began)
        while let p = rest.first {
            do { try send(p) } catch {
                let full = (error as? MeshError) == .full
                if full && late < 1 { return }
                sequence = p.sequence
                rest = []
                skipped += 1
                needsKey = true
                if full { slower(now) } // other errors, for example while encryption is being set up, say nothing about the radio
                return
            }
            rest.removeFirst()
        }
        if late > 0.3 { slower(now) }
        else if now.timeIntervalSince(calmSince) >= 3 {
            bitRate = min(Self.rates.upperBound, bitRate * 11 / 10)
            calmSince = now
        }
    }
    private func slower(_ now: Date) {
        bitRate = max(Self.rates.lowerBound, bitRate * 2 / 3)
        calmSince = now
    }
    /// The last packet. Send it three times.
    func finish() -> StreamPacket {
        if let p = rest.first { sequence = p.sequence; rest = [] }
        return StreamPacket(codec: .h264, flags: sequence == 0 ? [.start, .end] : .end, stream: stream, sequence: sequence)
    }
}

/// Puts frames back together. After a loss it waits for the next key frame.
struct FrameAssembler {
    private var frame = Data(), expected: UInt16?, broken = true
    static let limit = 64 * 1024

    /// Returns a complete frame, if this packet finishes one.
    mutating func add(_ p: StreamPacket) -> Data? {
        if let e = expected, Int16(bitPattern: p.sequence &- e) < 0 { return nil } // late or repeated
        let gap = expected != p.sequence
        expected = p.sequence &+ 1
        // The sender may have given up on the frame before, so a key frame always starts afresh.
        if p.flags.contains(.keyFrame) && AnnexB.beginsKeyFrame(p.data) { frame = Data(); broken = false }
        else if gap { frame = Data(); broken = true }
        if broken { return nil }
        frame += p.data
        if frame.count > Self.limit { frame = Data(); broken = true }
        if broken || p.flags.contains(.more) { return nil }
        defer { frame = Data() }
        return frame.isEmpty ? nil : frame
    }
    /// The decoder could not use the last frame.
    mutating func reject() { broken = true; frame = Data() }
    var needsKey: Bool { broken }
}
