import BluetoothMessaging
import Foundation
import UserNotifications

/// Scope the reply to an exact incoming private text. A display name is never a destination.
struct PrivateReply: Equatable, Sendable {
    static let categoryID = WatchInbox.privateCategory
    static let actionID = "mesh.direct.reply"
    static var category: UNNotificationCategory {
        let reply = UNTextInputNotificationAction(identifier: actionID, title: "Reply privately",
                                                   options: [.authenticationRequired],
                                                   textInputButtonTitle: "Send", textInputPlaceholder: "Message")
        return UNNotificationCategory(identifier: categoryID, actions: [reply], intentIdentifiers: [],
                                      hiddenPreviewsBodyPlaceholder: "Private message", options: [])
    }
    let thread: String
    let source: UUID
    let text: String

    static func decode(action: String, category: String, request: String, thread: String, text: String?) -> Self? {
        guard action == actionID, category == categoryID, let source = UUID(uuidString: request),
              let peer = PeerID(thread), peer.hex == thread, let text else { return nil }
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        return Self(thread: thread, source: source, text: cleaned)
    }
}

extension ChatMessage {
    func canReply(in thread: String) -> Bool {
        !mine && state == .received && isPrivateText &&
            author?.hex == thread && thread != Conversation.publicID
    }
}

extension Conversation {
    /// An unsolicited message may have any display name. Start that conversation on the phone first.
    func permitsReply(to source: UUID) -> Bool {
        guard !isPublic, peer != nil,
              let index = messages.lastIndex(where: { $0.id == source }),
              messages[index].canReply(in: id) else { return false }
        return verified || messages[..<index].contains { $0.mine && $0.state == .delivered && $0.isPrivateText }
    }
}
