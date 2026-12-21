import Foundation

/// A timeout cannot tell us whether the phone accepted the text. Retain the exact request
/// until a matching line or a reply resolves it. Never schedule an automatic second send.
struct WatchHandoff: Equatable {
    private(set) var pending: WatchSend?
    private(set) var sending = false
    private(set) var failure: WatchUpdate.Result?
    struct Receipt: Equatable {
        let id: UUID
        let chat: UUID
    }
    private(set) var completed: Receipt?
    private(set) var drafts: [UUID: String] = [:]
    private var permissions: [UUID: String] = [:]

    func allows(_ draft: WatchSend) -> Bool {
        guard let address = draft.programAddress else { return draft.note == nil }
        return permissions[draft.chat] == address
    }

    mutating func edit(_ text: String, in chat: UUID) {
        guard pending?.chat != chat else { return }
        drafts[chat] = text.isEmpty ? nil : text
    }

    mutating func resetAttempt() {
        guard !sending else { return }
        pending = nil
        failure = nil
        completed = nil
    }

    mutating func begin(_ draft: WatchSend, allowProgram: Bool = false) -> Bool {
        guard draft.isValid, !sending, pending == nil || pending == draft else { return false }
        if let address = draft.programAddress {
            guard allowProgram || allows(draft) else { return false }
            permissions[draft.chat] = address
        }
        pending = draft
        completed = nil
        failure = nil
        sending = true
        return true
    }

    mutating func uncertain(_ id: UUID) {
        if pending?.id == id { sending = false }
    }

    mutating func finish(_ id: UUID, result: WatchUpdate.Result) {
        guard let draft = pending, draft.id == id else { return }
        sending = false
        pending = nil
        if result == .saved {
            drafts[draft.chat] = nil
            completed = Receipt(id: id, chat: draft.chat)
            failure = nil
        } else { failure = result }
    }

    mutating func reconcile(_ inbox: WatchInbox) {
        // Keep drafts while the phone is away or locked. A chat that's been hidden,
        // deleted or blocked must stop showing its unsent text, too.
        if inbox.phone != .unavailable {
            drafts = drafts.filter { inbox.chat($0.key) != nil }
            permissions = permissions.filter { inbox.chat($0.key)?.program?.address == $0.value }
        }
        guard let draft = pending else { return }
        if let chat = inbox.chat(draft.chat) {
            if let address = draft.programAddress {
                // A preview can arrive before the direct receipt, or in its place.
                // The same question can be asked twice. Match the exact handoff.
                if chat.program?.address == address, chat.program?.watchRequest == draft.id {
                    finish(draft.id, result: .saved)
                }
            } else if chat.lines.contains(where: { $0.id == draft.id && $0.state != .received }) {
                finish(draft.id, result: .saved)
            }
        } else if inbox.phone != .unavailable {
            finish(draft.id, result: .unavailable)
        }
    }
}
