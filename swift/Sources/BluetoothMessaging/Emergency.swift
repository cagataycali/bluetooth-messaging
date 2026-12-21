import Foundation

/// A call for help. It is published, so everybody in the mesh can read it, and signed, so nobody can change it.
/// Send it again and again until the person ends it; `counter` grows by one each time.
///
///     try mesh.publish(HelpCall(kind: .call, needs: [.hurt], counter: 1).encoded, topic: HelpCall.topic)
public struct HelpCall: Hashable, Codable, Sendable {
    public static let topic = "sos"
    /// Bytes of UTF-8 in the text. What is longer is cut.
    public static let maxText = 120

    public enum Kind: UInt8, Codable, Sendable {
        case call = 1, update, over
        /// Nobody is in danger: somebody tries out how this works. Always say so on screen.
        case practice
        /// The phone will be off soon. This is the last that others hear from it.
        case batteryEmpty
    }
    public struct Needs: OptionSet, Hashable, Codable, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let hurt = Needs(rawValue: 1), trapped = Needs(rawValue: 2), fire = Needs(rawValue: 4), waterOrFood = Needs(rawValue: 8)
        public static let medicine = Needs(rawValue: 16), cannotWalk = Needs(rawValue: 32), childAlone = Needs(rawValue: 64), other = Needs(rawValue: 128)
    }

    public var kind: Kind
    public var needs: Needs
    /// Nil means unknown, here and below.
    public var people, injured: Int?
    public var since: Date?
    public var counter: UInt16
    /// Percent.
    public var battery: Int?
    /// Seconds until the next message, in steps of 10. Who hears nothing for longer can say "silent since".
    public var next: TimeInterval
    public var place: Position.Fix?
    /// The basement is -1.
    public var floor: Int?
    /// Two letters, such as "en".
    public var language: String
    public var text: String

    public init(kind: Kind, needs: Needs = [], people: Int? = nil, injured: Int? = nil, since: Date? = nil, counter: UInt16, battery: Int? = nil,
                next: TimeInterval = 0, place: Position.Fix? = nil, floor: Int? = nil, language: String = "", text: String = "") {
        self.kind = kind; self.needs = needs; self.people = people; self.injured = injured; self.since = since; self.counter = counter
        self.battery = battery; self.next = next; self.place = place; self.floor = floor; self.language = language; self.text = text
    }
    public init?(_ data: Data) {
        var r = Reader(data)
        guard data.count >= 28, let k = r.kind(), let kind = Kind(rawValue: k) else { return nil }
        self.kind = kind
        needs = Needs(rawValue: r.byte())
        people = r.known()
        injured = r.known()
        since = r.time()
        counter = r.word()
        battery = r.known(100)
        next = TimeInterval(r.byte()) * 10
        let valid = r.byte() & 1 != 0, p = r.place()
        place = valid ? p : nil
        let f = Int8(bitPattern: r.byte())
        floor = f == -128 ? nil : Int(f)
        language = r.language()
        text = r.text(Self.maxText)
    }
    public var encoded: Data {
        var d = Data([0x10 | kind.rawValue, needs.rawValue, known(people), known(injured)])
        d.append(time: since)
        d.append(word: counter)
        d.append(contentsOf: [known(battery, 100), UInt8(clamping: Int((next / 10).rounded(.up))), place == nil ? 0 : 1])
        d.append(place: place)
        d.append(UInt8(bitPattern: floor.map { Int8(max(-127, min(127, $0))) } ?? -128))
        d.append(language: language)
        d.append(text: text, Self.maxText)
        return d
    }

    /// Seconds until the next repetition: after 10 and 30 seconds, every minute for 10 minutes, then every 5 minutes,
    /// with little battery every 15 and at the very end every 30.
    public static func pause(after elapsed: TimeInterval, battery: Int?) -> TimeInterval {
        if elapsed < 10 { return 10 - elapsed }
        if elapsed < 30 { return 30 - elapsed }
        if elapsed < 600 { return 60 }
        return (battery ?? 100) <= 5 ? 1800 : (battery ?? 100) < 20 ? 900 : 300
    }
    /// Whether this message counts, given the last one known from the same person and whether that call has ended.
    /// Practice never replaces or ends a real call, and a real call always replaces practice.
    public func counts(after old: HelpCall?, ended: Bool = false) -> Bool {
        guard let old else { return kind != .over }
        if kind == .over { return !ended && since == old.since && isNewer(than: old) }
        if kind == .practice && old.kind != .practice && !ended { return false }
        if kind != .practice && old.kind == .practice { return true }
        // The later start wins: an app that was installed again counts from the beginning.
        if let a = since, let b = old.since, a != b { return a > b }
        return isNewer(than: old)
    }
    /// The counter starts again at zero after 65535.
    private func isNewer(than other: HelpCall) -> Bool { Int16(bitPattern: counter &- other.counter) > 0 }
}

/// What a person says to a call for help. Never send one without a person having pressed something.
public struct HelpAnswer: Hashable, Codable, Sendable {
    public static let topic = "sos/seen"
    public static let maxText = 60
    public enum Kind: UInt8, Codable, Sendable { case read = 1, onTheWay, arrived, toldEmergencyServices }
    public var kind: Kind
    public var caller: PeerID
    /// Of the call that was answered.
    public var counter: UInt16
    /// Until arrival.
    public var minutes: Int?
    public var text: String

    public init(kind: Kind, caller: PeerID, counter: UInt16, minutes: Int? = nil, text: String = "") {
        self.kind = kind; self.caller = caller; self.counter = counter; self.minutes = minutes; self.text = text
    }
    public init?(_ data: Data) {
        var r = Reader(data)
        guard data.count >= 20, let k = r.kind(), let kind = Kind(rawValue: k), let id = r.id() else { return nil }
        self.kind = kind
        caller = id
        counter = r.word()
        minutes = r.known()
        text = r.text(Self.maxText)
    }
    public var encoded: Data {
        var d = Data([0x10 | kind.rawValue])
        withUnsafeBytes(of: caller.raw) { d.append(contentsOf: $0) }
        d.append(word: counter)
        d.append(known(minutes))
        d.append(text: text, Self.maxText)
        return d
    }
}

/// "I am safe", for everybody who knows the sender.
public struct SafeNotice: Hashable, Codable, Sendable {
    public static let topic = "safe"
    public static let maxText = 80
    public enum Kind: UInt8, Codable, Sendable { case safe = 1, needsSomething, atShelter }
    public var kind: Kind
    public var time: Date?
    public var battery: Int?
    /// Only a trial. Always say so on screen.
    public var practice: Bool
    /// Only if the person chose to add it.
    public var place: Position.Fix?
    public var language: String
    public var text: String

    public init(kind: Kind = .safe, time: Date? = Date(), battery: Int? = nil, practice: Bool = false, place: Position.Fix? = nil, language: String = "", text: String = "") {
        self.kind = kind; self.time = time; self.battery = battery; self.practice = practice; self.place = place; self.language = language; self.text = text
    }
    public init?(_ data: Data) {
        var r = Reader(data)
        guard data.count >= 21, let k = r.kind(), let kind = Kind(rawValue: k) else { return nil }
        self.kind = kind
        time = r.time()
        battery = r.known(100)
        let flags = r.byte(), p = r.place()
        place = flags & 1 != 0 ? p : nil
        practice = flags & 2 != 0
        language = r.language()
        text = r.text(Self.maxText)
    }
    public var encoded: Data {
        var d = Data([0x10 | kind.rawValue])
        d.append(time: time)
        d.append(contentsOf: [known(battery, 100), (place == nil ? 0 : 1) | (practice ? 2 : 0)])
        d.append(place: place)
        d.append(language: language)
        d.append(text: text, Self.maxText)
        return d
    }
}

// MARK: - Bytes. All numbers are little endian.

/// Reads from the front. The callers check the length first.
private struct Reader {
    private var d: Data
    init(_ d: Data) { self.d = d }
    mutating func take(_ n: Int) -> Data { defer { d = d.dropFirst(n) }; return Data(d.prefix(n)) }
    mutating func byte() -> UInt8 { take(1)[0] }
    mutating func word() -> UInt16 { UInt16(byte()) | UInt16(byte()) << 8 }
    mutating func known(_ most: Int = 254) -> Int? { let b = Int(byte()); return b <= most ? b : nil }
    /// The low half of the first byte. Nil for another version.
    mutating func kind() -> UInt8? { let b = byte(); return b >> 4 == 1 ? b & 15 : nil }
    mutating func time() -> Date? {
        let t = UInt32(word()) | UInt32(word()) << 16
        return t == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(t))
    }
    mutating func id() -> PeerID? { PeerID(take(16).map { String(format: "%02x", $0) }.joined()) }
    /// The same 12 bytes as in a shared position.
    mutating func place() -> Position.Fix? { Position(Data([Position().encoded[0], 1]) + take(12) + [0])?.fix }
    mutating func language() -> String {
        let l = take(2)
        return l.allSatisfy { (97...122).contains($0) } ? String(decoding: l, as: UTF8.self) : ""
    }
    mutating func text(_ most: Int) -> String { String(decoding: d, as: UTF8.self).oneLine(most) }
}

private func known(_ n: Int?, _ most: Int = 254) -> UInt8 { n.map { UInt8(max(0, min(most, $0))) } ?? 255 }

private extension Data {
    mutating func append(word w: UInt16) { append(contentsOf: [UInt8(w & 255), UInt8(w >> 8)]) }
    mutating func append(time t: Date?) {
        let s = t.map { UInt32(Swift.max(0, Swift.min(Double(UInt32.max), $0.timeIntervalSince1970))) } ?? 0
        append(word: UInt16(s & 65535))
        append(word: UInt16(s >> 16))
    }
    mutating func append(place p: Position.Fix?) {
        append(p == nil ? Data([0, 0, 0, 0, 0, 0, 0, 0, 255, 255, 255, 255]) : Position(fix: p).encoded.subdata(in: 2..<14))
    }
    mutating func append(language l: String) {
        let b = Data(l.lowercased().utf8.prefix(2))
        append(b.count == 2 && b.allSatisfy { (97...122).contains($0) } ? b : Data([0, 0]))
    }
    mutating func append(text t: String, _ most: Int) { append(Data(t.oneLine(most).utf8)) }
}

extension String {
    /// Without control characters and line breaks, and cut between characters: it is shown next to other text.
    func oneLine(_ most: Int) -> String {
        var s = String(String.UnicodeScalarView(unicodeScalars.map { $0.properties.generalCategory == .control || $0.value == 0x2028 || $0.value == 0x2029 ? " " : $0 }))
            .trimmingCharacters(in: .whitespaces)
        while s.utf8.count > most { s.removeLast() }
        return s
    }
}
