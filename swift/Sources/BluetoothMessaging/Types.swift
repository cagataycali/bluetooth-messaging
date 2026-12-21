import CBluetoothMessaging
import Foundation

/// A peer's address: a 128-bit hash of its public keys. Only the holder of the matching
/// private keys can use it, so comparing IDs (for example with a QR code) verifies a person.
public struct PeerID: Hashable, Codable, Sendable, CustomStringConvertible, LosslessStringConvertible {
    /// All 32 digits, in lower case. This is what to store and to compare.
    public let hex: String

    /// Reads 32 hexadecimal digits, for example from a QR code. Nil if it is something else.
    public init?(_ description: String) {
        var raw = btm_id()
        guard btm_id_parse(description, &raw) == 0 else { return nil }
        hex = description.lowercased()
    }
    init(_ raw: btm_id) {
        var raw = raw
        var out = [CChar](repeating: 0, count: 33)
        btm_id_hex(&raw, &out)
        hex = String(cString: out)
    }
    var raw: btm_id {
        var id = btm_id()
        btm_id_parse(hex, &id)
        return id
    }
    public var description: String { hex }
    /// The first eight digits: enough to tell peers apart on screen, not enough to verify one.
    public var short: String { String(hex.prefix(8)) }
    /// All digits in groups of four, for reading aloud.
    public var grouped: String {
        stride(from: 0, to: 32, by: 4).map { i in
            let a = hex.index(hex.startIndex, offsetBy: i)
            return String(hex[a..<hex.index(a, offsetBy: 4)])
        }.joined(separator: " ")
    }
    public init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let id = PeerID(s) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "bad peer ID"))
        }
        self = id
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(hex)
    }
}

/// What a message is, so that the receiver can show it without looking inside. `data` is for programs, not for people.
public enum MessageKind: UInt8, Codable, Sendable { case text = 1, image, video, audio, file, data }

/// What a device tells the others about itself.
public struct Capabilities: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }
    /// Forwards packets for other peers.
    public static let relay = Capabilities(rawValue: 1)
    /// Accepts large transfers.
    public static let media = Capabilities(rawValue: 2)
    /// An embedded device that mostly publishes.
    public static let sensor = Capabilities(rawValue: 4)
    /// Accepts few incoming connections and prefers to connect itself.
    public static let dials = Capabilities(rawValue: 8)
}

/// Somebody who can be reached now.
public struct Peer: Hashable, Sendable, Identifiable {
    public let id: PeerID
    /// What the person calls themselves. Two people can have the same name, only the ID is certain.
    public var name: String
    public var capabilities: Capabilities
    /// Devices between us and the peer; 0 means it is in direct Bluetooth range.
    public var hops: Int
}

/// Files and media are stored on disk. Small text and binary data normally arrive in memory.
public enum Payload: Sendable {
    case data(Data)
    /// A received file in `MessengerOptions.downloads`. It is yours to move or delete.
    case file(URL)
}

/// A complete message. The sender has been told that it arrived.
public struct ReceivedMessage: Sendable {
    public let from: PeerID
    /// The number from its `.offer` and `.receiving` events, unique only together with `from`.
    public let transfer: UInt32
    public let kind: MessageKind
    public let mime: String
    /// The file name that the sender gave. Show it, but do not use it as a path.
    public let name: String
    /// Bytes.
    public let size: UInt64
    public let payload: Payload
    /// Nil if it is not a text.
    public var text: String? {
        guard case .data(let d) = payload, kind == .text else { return nil }
        return String(decoding: d, as: UTF8.self)
    }
}

/// A message that begins to arrive. The fields mean the same as in `ReceivedMessage`.
public struct Offer: Sendable {
    public let from: PeerID
    public let transfer: UInt32
    public let kind: MessageKind
    public let mime: String
    public let name: String
    public let size: UInt64
    /// False if it is larger than `MessengerOptions.autoAcceptLimit` and needs `accept` or `reject`.
    public let accepted: Bool
}

/// Why a message did not arrive.
public enum TransferFailure: UInt8, Sendable, Codable {
    case none
    /// The other person refused it.
    case rejected
    /// One of the two sides stopped it.
    case cancelled
    /// No progress for too long, usually because the person is out of range. Send it again when they return.
    case timeout
    /// The other device lost what it had received, for example because the app was started again.
    case peerRestarted
    /// The other device has no room for another transfer. The library tries again by itself, so this is rare.
    case busy
    /// The file could not be read here, or not be stored because the disk is full.
    case unreadable
}

/// Whether Bluetooth can be used. `unauthorized`: the user has not allowed it for this app, which only they can change in Settings.
public enum BluetoothState: Sendable, Equatable { case starting, on, off, unauthorized, unsupported }

/// What a `Messenger` reports.
public enum MeshEvent: Sendable {
    case bluetooth(BluetoothState)
    /// Somebody can be reached now, directly or through others.
    case peerUp(Peer)
    /// Their name, their distance or what they can do has changed.
    case peerUpdated(Peer)
    /// Nothing heard from them for about 105 seconds.
    case peerDown(PeerID)
    /// Encryption with this peer is set up, so datagrams go through from now on. Messages do not need to wait for it.
    case secured(PeerID)
    /// Something has arrived completely.
    case message(ReceivedMessage)
    /// Something that needs more than one packet begins to arrive.
    case offer(Offer)
    /// Progress: `bytes` of `size`.
    case receiving(from: PeerID, transfer: UInt32, bytes: UInt64, size: UInt64)
    /// Progress: the other side has confirmed `bytes` of `size`.
    case sending(to: PeerID, transfer: UInt32, bytes: UInt64, size: UInt64)
    /// The recipient's device confirmed the complete message.
    case delivered(to: PeerID, transfer: UInt32)
    /// A message will not arrive, ours (`outgoing`) or one from them.
    case failed(peer: PeerID, transfer: UInt32, outgoing: Bool, reason: TransferFailure)
    /// Somebody published on a topic that we subscribe to. `name` is empty if we have not heard from them before.
    /// `encrypted`: it was readable only with one of our channel keys.
    case published(from: PeerID, name: String, topic: String, data: Data, encrypted: Bool)
    /// One more device next to us got a publication of ours, see `Publication`. `neighbors` is the new total.
    case passedOn(publication: UInt32, neighbors: Int, to: PeerID)
    /// A small packet from `Messenger.datagram(_:to:bulk:)`.
    case datagram(from: PeerID, data: Data)
    /// One packet of live voice, video or text that a peer sends to us alone. See `StreamPacket`.
    case stream(from: PeerID, StreamPacket)
    /// Where a peer is, and how well it hears us. See `Position`.
    case position(from: PeerID, Position)
    /// How well we hear a directly connected peer, in dBm. Only while `measuresSignal` is on.
    case signal(from: PeerID, rssi: Int)
    /// A device next to us speaks a different version of the protocol. One of the two needs an update before they can talk.
    case otherVersion(newer: Bool)
}

/// What became of something that we published. Nobody confirms that they have read it.
public struct Publication: Hashable, Sendable {
    /// Comes back in the `.passedOn` event.
    public let number: UInt32
    /// How many devices next to us got it at once. A device that has just connected, and has not shown yet who it is, gets it
    /// as soon as it does, within a minute, and then `.passedOn` brings the new total. Devices that connect later do not:
    /// if nobody was connected, publish it again at the next `.peerUp`.
    public let passedTo: Int
}

/// What peers tell each other so that they can be found. Bluetooth alone gives a rough distance but
/// no direction, so the direction comes from each device's own GPS, which works without internet.
public struct Position: Hashable, Sendable {
    /// A position from GPS.
    public struct Fix: Hashable, Codable, Sendable {
        public var latitude, longitude: Double
        /// 68% of the time the true position is within this many metres.
        public var accuracy: Double
        /// Seconds since it was measured.
        public var age: TimeInterval
        public init(latitude: Double, longitude: Double, accuracy: Double, age: TimeInterval = 0) {
            self.latitude = latitude; self.longitude = longitude; self.accuracy = accuracy; self.age = age
        }
        /// Metres, and degrees clockwise from true north.
        public func direction(to other: Fix) -> (distance: Double, bearing: Double) {
            var d = 0.0, b = 0.0
            btm_direction(latitude, longitude, other.latitude, other.longitude, &d, &b)
            return (d, b)
        }
    }
    /// Nil if the sender does not know or does not share it.
    public var fix: Fix?
    /// How strongly the sender hears the receiver of this message, in dBm.
    public var signal: Int?
    /// The sender no longer shares its position.
    public var stopped = false
    public init(fix: Fix? = nil, signal: Int? = nil, stopped: Bool = false) { self.fix = fix; self.signal = signal; self.stopped = stopped }

    init?(_ d: Data) {
        var p = btm_position()
        guard btm_position_decode([UInt8](d), d.count, &p) == 0 else { return nil }
        if p.has_position != 0 { fix = Fix(latitude: p.lat, longitude: p.lon, accuracy: Double(p.accuracy_m), age: TimeInterval(p.age_s)) }
        if p.has_signal != 0 { signal = Int(p.rssi) }
        stopped = p.stop != 0
    }
    var encoded: Data {
        var p = btm_position()
        if let f = fix {
            p.has_position = 1; p.lat = f.latitude; p.lon = f.longitude
            p.accuracy_m = Float(f.accuracy); p.age_s = UInt16(clamping: Int(f.age))
        }
        if let s = signal { p.has_signal = 1; p.rssi = Int8(clamping: s) }
        p.stop = stopped ? 1 : 0
        var out = [UInt8](repeating: 0, count: Int(BTM_POSITION_LEN))
        btm_position_encode(&p, &out)
        return Data(out)
    }
}

/// Why a call was not possible. What goes wrong later comes as a `.failed` event.
public struct MeshError: Error, CustomStringConvertible, Equatable, Sendable {
    /// No room right now: try again later, or send less.
    public static let full = MeshError(code: -2)
    /// Encryption is being set up: try again shortly.
    public static let noSession = MeshError(code: -5)
    /// The error number of the C library.
    public let code: Int32
    public var description: String {
        switch code {
        case -1: return "invalid argument"
        case -2: return "no room right now, try again later"
        case -3: return "too big"
        case -4: return "not found"
        case -5: return "encryption is being set up, try again shortly"
        default: return "error \(code)"
        }
    }
    static func check(_ r: Int32) throws { if r != 0 { throw MeshError(code: r) } }
}
