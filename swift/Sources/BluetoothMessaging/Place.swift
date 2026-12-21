import Foundation

/// A place that somebody shares once, for example a meeting point. It travels as an ordinary text message that
/// consists of a `geo:` URI (RFC 5870), so a client that knows nothing about places still shows the coordinates.
///
///     try mesh.send(text: Place(latitude: 41.00824, longitude: 28.97836, label: "Meeting point").uri, to: peer)
///     if let place = Place(message.text) { ... }
public struct Place: Hashable, Codable, Sendable, Identifiable {
    public var id: String { uri }
    public var latitude, longitude: Double
    /// The true position is probably within this many metres.
    public var accuracy: Double?
    public var label: String
    /// Bytes of UTF-8 in a label. What is longer is cut when the URI is written.
    public static let maxLabel = 60

    public init(latitude: Double, longitude: Double, accuracy: Double? = nil, label: String = "") {
        self.latitude = latitude; self.longitude = longitude; self.accuracy = accuracy; self.label = label
    }

    /// Reads a message. Nil unless all of it is one valid `geo:` URI. Unknown parameters are ignored.
    public init?(_ text: String) {
        guard text.utf8.count <= 1000, text.prefix(4).lowercased() == "geo:" else { return nil }
        let parts = text.dropFirst(4).split(separator: ";", omittingEmptySubsequences: false)
        let numbers = parts[0].split(separator: ",", omittingEmptySubsequences: false).map(Self.number)
        // A third number is the altitude, which has no use here.
        guard (2...3).contains(numbers.count), !numbers.contains(nil), let lat = numbers[0], let lon = numbers[1],
              abs(lat) <= 90, abs(lon) <= 180 else { return nil }
        latitude = lat
        longitude = lon
        label = ""
        for p in parts.dropFirst() {
            let pair = p.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false), value = pair.count == 2 ? pair[1] : ""
            guard !pair[0].isEmpty, p.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) else { return nil }
            switch pair[0].lowercased() {
            case "u":
                guard let u = Self.number(value), u >= 0 else { return nil }
                accuracy = u
            case "label":
                guard let l = String(value).removingPercentEncoding, l.utf8.count <= Self.maxLabel else { return nil }
                label = l.oneLine(Self.maxLabel)
            case "crs" where value.lowercased() != "wgs84": return nil // another planet, or another grid
            default: break
            }
        }
    }

    /// The text to send: coordinates with 5 or 6 decimals, which is better than a metre.
    public var uri: String {
        var s = "geo:" + Self.degrees(latitude) + "," + Self.degrees(longitude)
        if let a = accuracy, a.isFinite, a >= 0 { s += ";u=\(Int(min(a, 1e6).rounded(.up)))" }
        let l = label.oneLine(Self.maxLabel)
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        if !l.isEmpty { s += ";label=" + (l.addingPercentEncoding(withAllowedCharacters: plain) ?? "") }
        return s
    }
    /// For measuring distance and direction.
    public var fix: Position.Fix { .init(latitude: latitude, longitude: longitude, accuracy: accuracy ?? 0) }

    private static func number(_ s: Substring) -> Double? {
        s.range(of: #"^-?[0-9]{1,15}(\.[0-9]{1,20})?$"#, options: .regularExpression) == nil ? nil : Double(s)
    }
    private static func degrees(_ d: Double) -> String {
        var s = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), d)
        if s.last == "0" { s.removeLast() }
        return s == "-0.00000" ? "0.00000" : s
    }
}
