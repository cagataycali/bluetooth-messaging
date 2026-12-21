import BluetoothMessaging
import Foundation

/// A local list of literal phrases. Only incoming chat text goes through it.
struct MutedWords: Equatable {
    static let key = "mutedWords"
    static let limit = 32
    private(set) var words: [String] = []
    private var patterns: [Data] = []
    var isEmpty: Bool { words.isEmpty }

    init(_ words: [String] = []) {
        for word in words.prefix(Self.limit) { add(word) }
    }

    enum Problem: String {
        case empty = "Enter a word or phrase."
        case duplicate = "Already on your list."
        case long = "Try a shorter phrase."
        case full = "Remove a word to add another."
    }
    func problem(with word: String) -> Problem? {
        guard words.count < Self.limit else { return .full }
        guard word.utf8.count <= 256, word.count <= 64 else { return .long }
        let pattern = Self.fold(word)
        if pattern.isEmpty { return .empty }
        return patterns.contains(pattern) ? .duplicate : nil
    }

    @discardableResult
    mutating func add(_ word: String) -> Bool {
        guard problem(with: word) == nil else { return false }
        words.append(word.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        patterns.append(Self.fold(word))
        return true
    }

    mutating func remove(_ word: String) {
        guard let index = words.firstIndex(of: word) else { return }
        words.remove(at: index)
        patterns.remove(at: index)
    }

    func matches(_ text: String) -> Bool {
        guard !isEmpty else { return false }
        // A place is sent as a URI. Filter the decoded label the recipient would see.
        let body = Self.fold(Place(text)?.label ?? text)
        // One normalization per body. Literal byte matching also avoids doing
        // a full locale-aware search on long messages for every entry.
        return patterns.contains { body.range(of: $0) != nil }
    }

    private static func fold(_ value: String) -> Data {
        let folded = value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                   locale: Locale(identifier: "en_US_POSIX"))
        var result = ""
        result.reserveCapacity(folded.utf8.count)
        var space = false
        for scalar in folded.unicodeScalars {
            if scalar.properties.isWhitespace { space = !result.isEmpty; continue }
            if scalar.properties.isDefaultIgnorableCodePoint || scalar.properties.generalCategory == .control { continue }
            if space { result.append(" "); space = false }
            result.unicodeScalars.append(scalar)
        }
        return Data(result.utf8)
    }
}
