import CBluetoothMessaging
import Foundation

/// One packet of a live stream: push-to-talk voice, small video, or text while it is typed. Send it to one
/// peer with `Messenger.send(_:to:)`, which arrives as a `.stream` event, or to everyone with
/// `Messenger.publish(_:topic:)`, which arrives as `.published`: pass its data to `StreamPacket(_:)`.
/// Lost packets are not repeated, because late speech is useless.
public struct StreamPacket: Hashable, Sendable {
    public enum Codec: UInt8, Sendable {
        /// One byte about the stream with this number. 1: "please send a key frame".
        case control = 0
        /// One to three Opus packets of 20 ms, mono, each after one byte with its length.
        case opus = 1
        /// A piece of one H.264 access unit in Annex B form. Key frames include their parameter sets.
        case h264 = 2
        /// Everything typed so far, replacing the packet before.
        case text = 3
    }
    public struct Flags: OptionSet, Hashable, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        /// First packet.
        public static let start = Flags(rawValue: 1)
        /// Last packet. Send it three times, unchanged.
        public static let end = Flags(rawValue: 2)
        /// Belongs to a video key frame.
        public static let keyFrame = Flags(rawValue: 4)
        /// The frame continues in the next packet.
        public static let more = Flags(rawValue: 8)
    }
    /// Bytes of data that fit in one packet.
    public static let maxData = Int(BTM_STREAM_MAX)

    public var codec: Codec
    public var flags: Flags
    /// A random number that the sender picks for each stream.
    public var stream: UInt16
    /// Counts the packets of a stream from 0 and wraps.
    public var sequence: UInt16
    public var data: Data

    public init(codec: Codec, flags: Flags = [], stream: UInt16, sequence: UInt16, data: Data = Data()) {
        self.codec = codec; self.flags = flags; self.stream = stream; self.sequence = sequence; self.data = data
    }
    /// Reads a received packet. Nil if the data is something else.
    public init?(_ bytes: Data) {
        let parsed: StreamPacket? = bytes.withUnsafeBytes { b in
            var p = btm_stream_packet()
            guard btm_stream_decode(b.bindMemory(to: UInt8.self).baseAddress, b.count, &p) == 0, let c = Codec(rawValue: p.codec) else { return nil }
            return StreamPacket(codec: c, flags: .init(rawValue: p.flags), stream: p.stream, sequence: p.seq, data: Data(bytes: p.data, count: Int(p.len)))
        }
        guard let parsed else { return nil }
        self = parsed
    }
    /// Throws if there are more than `maxData` bytes of data.
    public func encoded() throws -> Data {
        var out = [UInt8](repeating: 0, count: Int(BTM_STREAM_HEADER) + data.count)
        let n = data.withUnsafeBytes { withC($0) { btm_stream_encode($0, &out) } }
        if n < 0 { throw MeshError(code: n) }
        return Data(out)
    }
    fileprivate func withC<T>(_ bytes: UnsafeRawBufferPointer, _ f: (UnsafePointer<btm_stream_packet>) -> T) -> T {
        var p = btm_stream_packet(codec: codec.rawValue, flags: flags.rawValue, stream: stream, seq: sequence,
                                  data: bytes.bindMemory(to: UInt8.self).baseAddress, len: UInt32(bytes.count))
        return f(&p)
    }
}

/// Puts the packets of one stream back in order and absorbs uneven arrival: push packets as they
/// arrive, and take one per packet duration.
public struct JitterBuffer {
    public enum Next: Equatable, Sendable {
        case packet(Data, StreamPacket.Flags)
        /// This packet is missing: conceal it.
        case lost
        /// Still collecting, or ran dry: play silence and ask again.
        case wait
        /// The stream has ended and everything was played.
        case done
    }
    private var raw = btm_jitter()

    /// `depth`: packets to collect before playing starts.
    public init(depth: Int = 3) { btm_jitter_init(&raw, Int32(clamping: depth)) }

    public mutating func push(_ packet: StreamPacket) {
        packet.data.withUnsafeBytes { b in packet.withC(b) { btm_jitter_push(&raw, $0) } }
    }
    public mutating func pop() -> Next {
        var out = [UInt8](repeating: 0, count: StreamPacket.maxData), flags: UInt8 = 0
        switch btm_jitter_pop(&raw, &out, &flags) {
        case let n where n >= 0: return .packet(Data(out[..<Int(n)]), .init(rawValue: flags))
        case Int32(BTM_JITTER_LOST): return .lost
        case Int32(BTM_JITTER_DONE): return .done
        default: return .wait
        }
    }
}

public extension Messenger {
    /// Send one packet of a live stream to a peer, encrypted. Video waits behind everything else and throws
    /// `MeshError.full` when the radio cannot keep up: skip the rest of that frame. Until encryption is set
    /// up it throws `MeshError.noSession`: try again shortly.
    func send(_ packet: StreamPacket, to peer: PeerID) throws {
        try datagram(packet.encoded(), to: peer, bulk: packet.codec == .h264)
    }
    /// Send one packet of a live stream to everyone in the mesh.
    func publish(_ packet: StreamPacket, topic: String, channelKey: Data? = nil) throws {
        try publish(packet.encoded(), topic: topic, channelKey: channelKey)
    }
}
