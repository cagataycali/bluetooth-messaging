import BluetoothMessaging
import Foundation

extension ChatMessage {
    var isPrivateText: Bool {
        kind == .text && !text.isEmpty && file == nil && safe == nil && live != true && filtered != true && place == nil
    }

    fileprivate func watchLine(in thread: String) -> WatchInbox.Line? {
        guard isPrivateText, mine || canReply(in: thread) else { return nil }
        let delivery: WatchInbox.Delivery
        switch state {
        case .received: delivery = .received
        case .waiting: delivery = .waiting
        case .sending: delivery = .sending
        case .delivered: delivery = .delivered
        case .failed: delivery = .failed
        case .passed, .receiving: return nil
        }
        var preview = text
        if text.utf8.count > WatchInbox.previewBytes {
            // Do not split a multi-byte character at the preview boundary.
            var bytes = 0
            preview = String(text.prefix { character in
                bytes += character.utf8.count
                return bytes <= WatchInbox.previewBytes
            }) + "…"
        }
        return .init(id: id, text: preview, date: date, state: delivery)
    }
}

extension Conversation {
    /// A new chat with the same person has a new first message. An old Watch screen cannot reopen it.
    var watchID: UUID? {
        guard !isPublic, peer != nil, let first = messages.first,
              verified || messages.contains(where: { $0.mine && $0.state == .delivered && $0.isPrivateText })
        else { return nil }
        return first.id
    }

    fileprivate func watchChat(hops: Int?) -> WatchInbox.Chat? {
        guard let key = watchID else { return nil }
        let recent = messages.reversed().lazy.compactMap { $0.watchLine(in: id) }.prefix(WatchInbox.lineLimit)
        guard !recent.isEmpty else { return nil }
        let label = limitedName(name).trimmingCharacters(in: .whitespacesAndNewlines)
        return .init(id: key, name: label.isEmpty ? "Unknown" : label, verified: verified, hops: hops,
                     lines: Array(recent.reversed()))
    }
}

extension AppModel {
    func watchInbox() -> WatchInbox {
        guard !watchChatsHidden else { return .init(phone: .hidden) }
        guard mesh != nil else { return .init(phone: .unavailable) }
        guard !name.isEmpty else { return .init(phone: .setup) }
        let phone: WatchInbox.Phone
        switch bluetooth {
        case .on: phone = .ready
        case .starting: phone = .starting
        case .off: phone = .bluetoothOff
        case .unauthorized: phone = .permission
        case .unsupported: phone = .unsupported
        }
        let inRange = bluetooth == .on ? peers : [:]
        let recent = conversations.compactMap { chat -> WatchInbox.Chat? in
            guard blocked[chat.id] == nil, chat.peer.flatMap({ programs.available[$0] }) == nil else { return nil }
            return chat.watchChat(hops: chat.peer.flatMap { inRange[$0]?.hops })
        }.sorted { ($0.lines.last?.date ?? .distantPast) > ($1.lines.last?.date ?? .distantPast) }
        // Do not ask someone to pick between two people with identical display names on a tiny screen.
        let counts = Dictionary(grouping: recent, by: { $0.name.lowercased() })
        let chats = recent.filter { counts[$0.name.lowercased()]?.count == 1 }
        let offered = programs.available.values.filter { inRange[$0.id] != nil && blocked[$0.id.hex] == nil }
            .sorted { ($0.name, $0.id.hex) < ($1.name, $1.id.hex) }.prefix(12)
        let menu = offered.map { info -> WatchInbox.Chat in
            let call = programs.exchanges[info.id]
            let item = WatchInbox.Program(address: info.id.hex, detail: info.detail,
                question: Self.preview(call?.question ?? ""), status: call?.status ?? "",
                response: Self.preview(call?.failure ?? call?.response ?? ""), busy: call?.active == true,
                watchRequest: call?.watchRequest)
            return .init(id: info.sessionID, name: info.name, verified: false, hops: inRange[info.id]?.hops,
                         lines: [], program: item)
        }
        return .init(phone: phone, nearby: inRange.count, chats: Array(chats.prefix(WatchInbox.chatLimit)), programs: menu,
                     hasDuplicateNames: chats.count < recent.count)
    }

    static func preview(_ text: String) -> String {
        guard text.utf8.count > 512 else { return text }
        // Keep the growing end of the answer visible.
        var bytes = text.utf8.suffix(509)
        while let first = bytes.first, first & 0xc0 == 0x80 { bytes = bytes.dropFirst() }
        return "…" + String(decoding: bytes, as: UTF8.self)
    }

    func answerWatch(_ request: WatchRequest) -> WatchUpdate {
        switch request {
        case .refresh: return WatchUpdate(inbox: watchInbox())
        case .send(let draft):
            let result = acceptWatchMessage(draft)
            return WatchUpdate(inbox: watchInbox(), result: result)
        }
    }

    private func acceptWatchMessage(_ draft: WatchSend) -> WatchUpdate.Result {
        guard draft.isValid else { return .invalid }
        if let note = draft.note {
            guard let address = draft.programAddress, let peer = PeerID(address),
                  watchInbox().programs?.contains(where: { $0.id == draft.chat && $0.program?.address == address }) == true,
                  let info = programs.available[peer], info.sessionID == draft.chat else { return .unavailable }
            if let saved = programs.watchResult(draft.id, peer: info.id, text: draft.text, tell: note) { return saved }
            return programs.send(draft.text, to: info.id, tell: note, model: self, watchRequest: draft) ? .saved : .unavailable
        }
        guard Place(draft.text) == nil else { return .invalid }
        guard mesh != nil, !name.isEmpty, !watchChatsHidden,
              let chat = conversations.first(where: { $0.messages.first?.id == draft.chat }),
              blocked[chat.id] == nil, chat.watchID == draft.chat else { return .unavailable }

        // Reconcile a lost iPhone response, even if the conversation has since fallen out of Recents.
        if let prior = chat.messages.last(where: { $0.id == draft.id }) {
            return prior.mine && prior.isPrivateText && prior.text == draft.text ? .saved : .invalid
        }
        guard watchInbox().chat(draft.chat) != nil else { return .unavailable }
        guard !conversations.contains(where: { $0.messages.contains { $0.id == draft.id } }) else { return .invalid }
        let message = ChatMessage(id: draft.id, mine: true, kind: .text, text: draft.text, state: .waiting)
        return enqueuePrivate(message, in: chat.id) == nil ? .storageError : .saved
    }
}
