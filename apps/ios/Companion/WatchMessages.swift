import Foundation

/// Only short, private text and current reach cross the paired-device link.
/// Chat IDs are local to this copy of the conversation. Only a program's public address is shared for identity checks.
struct WatchInbox: Codable, Equatable, Sendable {
    enum Phone: String, Codable, Sendable {
        case setup, hidden, unavailable, starting, ready, bluetoothOff, permission, unsupported
    }
    enum Delivery: String, Codable, Sendable {
        case received, waiting, sending, delivered, failed
    }
    struct Line: Identifiable, Codable, Equatable, Sendable {
        let id: UUID
        let text: String
        let date: Date
        let state: Delivery
    }
    struct Program: Codable, Equatable, Sendable {
        let address: String
        let detail: String
        let question: String
        let status: String
        let response: String
        let busy: Bool
        // Issued locally by this Watch, never taken from the program's reply.
        var watchRequest: UUID?
    }
    struct Chat: Identifiable, Codable, Equatable, Sendable {
        let id: UUID
        let name: String
        let verified: Bool
        let hops: Int?
        let lines: [Line]
        var program: Program?
    }
    let phone: Phone
    var nearby = 0
    var chats: [Chat] = []
    var programs: [Chat]?
    var hasDuplicateNames = false

    static let chatLimit = 8
    static let lineLimit = 3
    static let previewBytes = 240
    static let replyBytes = 512
    static let privateCategory = "mesh.direct.text"
    func chat(_ id: UUID) -> Chat? { chats.first { $0.id == id } ?? programs?.first { $0.id == id } }

    /// Resolve the notification's existing UUID against the current preview. An old
    /// notification cannot identify a new conversation, even with the same person.
    func chatForNotice(_ source: UUID) -> UUID? {
        chats.first { chat in
            chat.lines.contains { $0.id == source && $0.state == .received }
        }?.id
    }
}

/// The Watch reuses this ID if a handoff times out. The iPhone saves it as the outgoing message ID.
struct WatchSend: Codable, Equatable, Sendable {
    let id: UUID
    let chat: UUID
    let text: String

    // nil means an ordinary private reply. Explicitly distinguish a program action.
    let note: Bool?
    let programAddress: String?
    init(id: UUID = UUID(), chat: UUID, text: String, note: Bool? = nil, programAddress: String? = nil) {
        self.note = note
        self.programAddress = programAddress
        self.id = id
        self.chat = chat
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isValid: Bool {
        (note == nil) == (programAddress == nil) && !text.isEmpty && text.utf8.count <= WatchInbox.replyBytes &&
            text == text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum WatchRequest: Codable, Equatable, Sendable {
    case refresh
    case send(WatchSend)
}

struct WatchUpdate: Codable, Equatable, Sendable {
    enum Result: String, Codable, Sendable {
        case saved, unavailable, invalid, storageError
    }
    let inbox: WatchInbox
    var issued = Date()
    var result: Result?
}

/// WatchConnectivity delivers the messages immediately. No deferred send queue or application context.
enum WatchWire {
    private static let limit = 48 * 1024
    static func encode<T: Encodable>(_ value: T) -> Data? {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(value), data.count <= limit else { return nil }
        return data
    }
    static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        guard !data.isEmpty, data.count <= limit else { return nil }
        return try? PropertyListDecoder().decode(type, from: data)
    }
}
