#if targetEnvironment(simulator)
import BluetoothMessaging
@testable import Mesh
import UserNotifications
import XCTest

/// Disposable simulator, in-process transports and temporary peers only. No radio and no iCloud.
@MainActor final class WatchReplyTests: XCTestCase {
    // A delayed save from a different simulated phone must never seed the next test.
    private let database = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")

    override func setUp() async throws {
        UserDefaults.standard.set("Ada", forKey: "name")
        UserDefaults.standard.removeObject(forKey: "blocked")
        UserDefaults.standard.removeObject(forKey: "hideWatchChats")
        UserDefaults.standard.removeObject(forKey: "hidePrivateAlerts")
        addTeardownBlock { [database] in try? FileManager.default.removeItem(at: database) }
    }
    private func waitFor(_ check: () -> Bool) async throws {
        for _ in 0..<300 where !check() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(check())
    }
    private func conversation() async throws -> (AppModel, Peer, ChatMessage) {
        let model = AppModel(database: database, identity: { Identity() })
        try await waitFor { model.peers.values.contains { $0.hops == 1 } }
        let far = try XCTUnwrap(model.peers.values.first { $0.hops == 1 })
        XCTAssertTrue(model.send(text: "Where are you?", to: far.id.hex))
        try await waitFor {
            model.conversation(far.id.hex)?.messages.contains { !$0.mine && $0.text == "You said: Where are you?" } ?? false
        }
        let source = try XCTUnwrap(model.conversation(far.id.hex)?.messages.last)
        XCTAssertTrue(source.canReply(in: far.id.hex))
        try await waitFor { model.conversation(far.id.hex)?.permitsReply(to: source.id) == true }
        return (model, far, source)
    }
    func testSystemReplyAndPrivacy() async throws {
        let category = PrivateReply.category
        XCTAssertEqual(category.actions.count, 1)
        let action = try XCTUnwrap(category.actions.first as? UNTextInputNotificationAction)
        XCTAssertTrue(action.options.contains(.authenticationRequired))
        XCTAssertFalse(action.options.contains(.foreground))
        let user = Identity().id, thread = user.hex
        let text = ChatMessage(mine: false, author: user, kind: .text, text: "Hi", state: .received)
        XCTAssertFalse(text.canReply(in: Conversation.publicID))
        XCTAssertFalse(text.canReply(in: Identity().id.hex))
        var privateData = text
        privateData.text = Place(latitude: 1, longitude: 1, accuracy: 5, label: "Here").uri
        XCTAssertFalse(privateData.canReply(in: thread))
        privateData = text; privateData.kind = .audio
        XCTAssertFalse(privateData.canReply(in: thread))
        privateData = text; privateData.mine = true
        XCTAssertFalse(privateData.canReply(in: thread))
        let source = UUID()
        for t in ["", "public", "sos", "sos:" + thread, "Mia"] {
            XCTAssertNil(PrivateReply.decode(action: action.identifier, category: category.identifier,
                                             request: source.uuidString, thread: t, text: "Hi"))
        }
        for (act, cat, contents) in [("wrong",category.identifier,"ok"),(UNNotificationDismissActionIdentifier,category.identifier,"ok"),
                                     (action.identifier,"wrong","ok"),(action.identifier,category.identifier,"  ")] {
            XCTAssertNil(PrivateReply.decode(action: act, category: cat, request: source.uuidString, thread: thread, text: contents))
        }
    }
    func testOneReplyThroughAnIntermediatePhone() async throws {
        let (model, far, source) = try await conversation()
        let id = far.id.hex
        let other = try XCTUnwrap(model.peers.values.first { $0.hops == 0 })
        model.drafts[id] = "Unfinished on iPhone"
        model.selection = .chat(Conversation.publicID)
        let answer = try XCTUnwrap(PrivateReply.decode(action: PrivateReply.actionID, category: PrivateReply.categoryID,
                                                      request: source.id.uuidString, thread: id, text: "  On my way 🎶  "))
        XCTAssertEqual(model.replyPrivately(.init(thread: other.id.hex, source: source.id, text: "wrong")), .unavailable)
        XCTAssertEqual(model.replyPrivately(answer), .accepted)
        XCTAssertEqual(model.replyPrivately(answer), .duplicate)
        try await waitFor {
            let messages = model.conversation(id)?.messages ?? []
            return messages.contains { $0.replyToNotice == source.id && $0.state == .delivered } &&
                messages.contains { !$0.mine && $0.text == "You said: On my way 🎶" }
        }
        XCTAssertEqual(model.conversation(id)?.messages.filter { $0.replyToNotice == source.id }.count, 1)
        XCTAssertEqual(model.drafts[id], "Unfinished on iPhone")
        XCTAssertEqual(model.selection, .chat(Conversation.publicID))
        XCTAssertFalse(model.conversation(Conversation.publicID)?.messages.contains { $0.text == answer.text } ?? false)
        XCTAssertFalse(model.conversation(other.id.hex)?.messages.contains { $0.text == answer.text } ?? false)
    }
    func testWaitsOnPhoneAndDeliversOnlyAfterReconnect() async throws {
        let (model, far, source) = try await conversation()
        let id = far.id.hex
        model.handle(.peerDown(far.id))
        let reply = PrivateReply(thread: id, source: source.id, text: "Meet by the stage?")
        XCTAssertEqual(model.replyPrivately(reply), .waiting)
        let onDisk = try JSONDecoder().decode([Conversation].self, from: Data(contentsOf: database))
        let saved = try XCTUnwrap(onDisk.first { $0.id == id }?.messages.last)
        XCTAssertEqual(saved.state, .waiting)
        XCTAssertEqual(saved.replyToNotice, source.id)
        XCTAssertEqual(model.replyPrivately(reply), .duplicate)
        model.handle(.peerUp(far))
        try await waitFor {
            model.conversation(id)?.messages.first { $0.id == saved.id }?.state == .delivered
        }
    }
    func testStaleActionsCannotResurrectChats() async throws {
        let (model, far, source) = try await conversation()
        let id = far.id.hex
        let answer = PrivateReply(thread: id, source: source.id, text: "On my way")
        model.selection = .chat(id)
        model.openNotification("")
        XCTAssertNil(model.selection)
        model.openNotification(id)
        XCTAssertEqual(model.selection, .chat(id))
        model.delete(id)
        XCTAssertEqual(model.replyPrivately(answer), .unavailable)
        model.open(far)
        XCTAssertEqual(model.replyPrivately(answer), .unavailable)
        model.block(far.id, name: far.name)
        defer { model.unblock(id) }
        model.openNotification(id)
        XCTAssertEqual(model.replyPrivately(answer), .unavailable)
        XCTAssertNil(model.conversation(id))
        XCTAssertNil(model.selection)
        model.openNotification("sos")
        XCTAssertEqual(model.route, .home)
    }

    func testOnlyEstablishedPrivateThreadsAllowInput() {
        let peer = Identity().id, incoming = ChatMessage(mine: false, author: peer, kind: .text, text: "Are you here?", state: .received)
        var chat = Conversation(id: peer.hex, name: "Mia", messages: [incoming])
        XCTAssertFalse(chat.permitsReply(to: incoming.id))
        let outgoing = ChatMessage(mine: true, kind: .text, text: "By the stage", state: .delivered)
        chat.messages.append(outgoing)
        XCTAssertFalse(chat.permitsReply(to: incoming.id), "Don't turn an old first message into an eligible alert")
        chat.messages = [outgoing, incoming]
        XCTAssertTrue(chat.permitsReply(to: incoming.id))
        chat = Conversation(id: Conversation.publicID, name: "Mia", messages: chat.messages)
        XCTAssertFalse(chat.permitsReply(to: incoming.id))
        chat = Conversation(id: Identity().id.hex, name: "Mia", verified: true, messages: chat.messages)
        XCTAssertFalse(chat.permitsReply(to: incoming.id), "An identical display name must never redirect a private reply")
        chat = Conversation(id: peer.hex, name: "Mia", verified: true, messages: [incoming])
        XCTAssertTrue(chat.permitsReply(to: incoming.id))
        chat.messages[0].live = true
        XCTAssertFalse(chat.permitsReply(to: incoming.id))
        chat.messages[0].live = nil
        chat.messages[0].text = ""
        XCTAssertFalse(chat.permitsReply(to: incoming.id))
    }

    func testRestartDoesNotSendASecondCopy() async throws {
        let (model, far, source) = try await conversation()
        let reply = PrivateReply(thread: far.id.hex, source: source.id, text: "See you there")
        model.handle(.peerDown(far.id))
        XCTAssertEqual(model.replyPrivately(reply), .waiting)
        let restored = AppModel(database: database, identity: { Identity() })
        XCTAssertEqual(restored.replyPrivately(reply), .duplicate)
        XCTAssertEqual(restored.conversation(far.id.hex)?.messages.filter { $0.replyToNotice == source.id }.count, 1)
        try await waitFor {
            restored.conversation(far.id.hex)?.messages.contains { $0.replyToNotice == source.id && $0.state == .delivered } ?? false
        }
        let before = try Data(contentsOf: database)
        let locked = AppModel(database: database, identity: { throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecInteractionNotAllowed)) })
        XCTAssertEqual(locked.replyPrivately(reply), .unavailable)
        XCTAssertEqual(try Data(contentsOf: database), before)
    }

    func testStorageErrorDoesNotTransmit() async throws {
        let (model, far, source) = try await conversation()
        let reply = PrivateReply(thread: far.id.hex, source: source.id, text: "Do not send")
        let initial = model.conversation(far.id.hex)?.messages
        try? FileManager.default.removeItem(at: database)
        try FileManager.default.createDirectory(at: database, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: database) }
        XCTAssertEqual(model.replyPrivately(reply), .unavailable)
        XCTAssertEqual(model.conversation(far.id.hex)?.messages, initial)
    }

    func testPairedWatchReceivesOnlyRecentPlainPrivateTexts() async throws {
        let (model, far, source) = try await conversation()
        let before = model.watchInbox()
        let chat = try XCTUnwrap(before.chats.first)
        XCTAssertEqual(before.chats.count, 1)
        XCTAssertEqual(chat.hops, 1)
        XCTAssertEqual(chat.lines.last?.id, source.id)
        XCTAssertEqual(chat.lines.last?.state, .received)
        XCTAssertEqual(before.chatForNotice(source.id), chat.id)
        XCTAssertNil(before.chatForNotice(try XCTUnwrap(chat.lines.first?.id)), "Outgoing lines never deep-link an alert")
        XCTAssertNil(before.chatForNotice(UUID()))
        XCTAssertNotEqual(chat.id.uuidString.lowercased(), far.id.hex)
        model.missed(far.name, far.id, in: far.id.hex)
        let place = Place(latitude: 51.4, longitude: -1, accuracy: 5, label: "Private place").uri
        XCTAssertTrue(model.send(text: place, to: far.id.hex))
        model.handle(.published(from: far.id, name: far.name, topic: AppModel.publicTopic,
                                data: Data("Public text".utf8), encrypted: false))
        let filter = model.watchInbox()
        XCTAssertEqual(filter.chats, before.chats)
        let encoded = try XCTUnwrap(WatchWire.encode(WatchUpdate(inbox: filter)))
        XCTAssertEqual(WatchWire.decode(WatchUpdate.self, from: encoded)?.inbox, filter)
        XCTAssertNil(encoded.range(of: Data(far.id.hex.utf8)))
        XCTAssertNil(encoded.range(of: Data("Private place".utf8)))
        XCTAssertNil(encoded.range(of: Data("Public text".utf8)))
        XCTAssertEqual(model.answerWatch(.send(.init(chat: chat.id, text: place))).result, .invalid)
    }

    func testRecentsBoundAndAmbiguousNames() throws {
        let labels = (1...10).map { "Friend \($0)" } + ["Jay", " jAy "]
        let chats = labels.enumerated().map { index, name in
            let messages = (1...5).map { offset in
                ChatMessage(mine: true, date: Date(timeIntervalSince1970: Double(10 * index + offset)),
                            kind: .text, text: "Text \(offset)", state: .delivered)
            }
            return Conversation(id: Identity().id.hex, name: name, messages: messages)
        }
        try FileManager.default.createDirectory(at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(chats).write(to: database)
        let model = AppModel(database: database, identity: { Identity() })
        let inbox = model.watchInbox()
        XCTAssertEqual(inbox.chats.count, WatchInbox.chatLimit)
        XCTAssertTrue(inbox.hasDuplicateNames)
        XCTAssertEqual(inbox.chats.map(\.name), Array(labels[2...9].reversed()))
        XCTAssertTrue(inbox.chats.allSatisfy { $0.lines.map(\.text) == ["Text 3", "Text 4", "Text 5"] })
        for index in [0, 10, 11] {
            let old = WatchSend(chat: try XCTUnwrap(chats[index].watchID), text: "Hi")
            XCTAssertEqual(model.answerWatch(.send(old)).result, .unavailable)
        }
        XCTAssertEqual(model.conversations.filter { !$0.isPublic }, chats)
    }

    func testUnicodeLimitsAndPhoneSettings() throws {
        let body = String(repeating: "a", count: WatchInbox.previewBytes - 1) + "🎸" + "hidden suffix"
        let first = ChatMessage(mine: true, kind: .text, text: body, state: .delivered)
        let chat = Conversation(id: Identity().id.hex, name: "Sam", messages: [first])
        try FileManager.default.createDirectory(at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode([chat]).write(to: database)
        let model = AppModel(database: database, identity: { Identity() })
        let id = try XCTUnwrap(chat.watchID)
        let lines = try XCTUnwrap(model.watchInbox().chat(id)?.lines)
        XCTAssertEqual(lines.first?.text, String(repeating: "a", count: WatchInbox.previewBytes - 1) + "…")
        XCTAssertTrue(WatchSend(chat: id, text: String(repeating: "🎸", count: WatchInbox.replyBytes / 4)).isValid)
        XCTAssertEqual(model.answerWatch(.send(.init(chat: id, text: String(repeating: "🎸", count: 129)))).result, .invalid)
        XCTAssertEqual(model.answerWatch(.send(.init(chat: id, text: "  \n"))).result, .invalid)
        model.handle(.bluetooth(.off))
        XCTAssertEqual(model.watchInbox().phone, .bluetoothOff)
        XCTAssertEqual(model.watchInbox().nearby, 0)
        model.handle(.bluetooth(.unauthorized))
        XCTAssertEqual(model.watchInbox().phone, .permission)
        model.watchChatsHidden = true
        model.privateAlertsHidden = true
        defer { model.watchChatsHidden = false; model.privateAlertsHidden = false }
        let restored = AppModel(database: database, identity: { Identity() })
        XCTAssertTrue(restored.privateAlertsHidden)
        XCTAssertEqual(restored.watchInbox(), WatchInbox(phone: .hidden))
        XCTAssertEqual(restored.answerWatch(.send(.init(chat: id, text: "Hi"))).result, .unavailable)
    }

    func testBackgroundReceiptReplacesQueuedCopyBeforeSuspension() async throws {
        let (model, far, _) = try await conversation()
        let chat = try XCTUnwrap(model.watchInbox().chats.first)
        let reply = WatchSend(chat: chat.id, text: "At the north entrance")
        model.active = false
        XCTAssertEqual(model.answerWatch(.send(reply)).result, .saved)
        try await waitFor {
            model.conversation(far.id.hex)?.messages.first { $0.id == reply.id }?.state == .delivered
        }
        let stored = try JSONDecoder().decode([Conversation].self, from: Data(contentsOf: database))
        let entries = stored.flatMap(\.messages).filter { $0.id == reply.id }
        XCTAssertEqual(entries.map(\.state), [.delivered])
    }

    func testWatchRequestThroughRelayAndDuplicateAfterLostConfirmation() async throws {
        let (model, far, _) = try await conversation()
        let chat = try XCTUnwrap(model.watchInbox().chats.first)
        model.drafts[far.id.hex] = "Phone draft"
        model.selection = .chat(Conversation.publicID)
        let draft = WatchSend(chat: chat.id, text: " On my way! ")
        let wire = try XCTUnwrap(WatchWire.encode(WatchRequest.send(draft)))
        let decoded = try XCTUnwrap(WatchWire.decode(WatchRequest.self, from: wire))
        XCTAssertEqual(decoded, .send(draft))
        XCTAssertEqual(model.answerWatch(decoded).result, .saved)
        XCTAssertEqual(model.answerWatch(decoded).result, .saved)
        try await waitFor {
            let messages = model.conversation(far.id.hex)?.messages ?? []
            return messages.contains { $0.id == draft.id && $0.state == .delivered } &&
                messages.contains { $0.text == "You said: On my way!" }
        }
        let final = model.answerWatch(.refresh).inbox
        XCTAssertEqual(final.chat(chat.id)?.lines.first(where: { $0.id == draft.id })?.state, .delivered)
        XCTAssertEqual(final.chat(chat.id)?.lines.count, WatchInbox.lineLimit)
        let changed = WatchSend(id: draft.id, chat: chat.id, text: "Different body")
        XCTAssertEqual(model.answerWatch(.send(changed)).result, .invalid)
        XCTAssertEqual(model.conversation(far.id.hex)?.messages.filter { $0.id == draft.id }.count, 1)
        XCTAssertEqual(model.drafts[far.id.hex], "Phone draft")
        XCTAssertEqual(model.selection, .chat(Conversation.publicID))
    }

    func testWaitingOnPhoneSurvivesRestartThenRevocationWins() async throws {
        let (model, far, _) = try await conversation()
        let chat = try XCTUnwrap(model.watchInbox().chats.first)
        model.handle(.peerDown(far.id))
        let draft = WatchSend(chat: chat.id, text: "Meet me at the gate")
        let saved = model.answerWatch(.send(draft))
        XCTAssertEqual(saved.result, .saved)
        XCTAssertEqual(saved.inbox.chat(chat.id)?.lines.last?.state, .waiting)
        XCTAssertNil(saved.inbox.chat(chat.id)?.hops)
        let restored = AppModel(database: database, identity: { Identity() })
        XCTAssertEqual(restored.answerWatch(.send(draft)).result, .saved)
        try await waitFor {
            restored.conversation(far.id.hex)?.messages.contains { $0.id == draft.id && $0.state == .delivered } ?? false
        }
        XCTAssertEqual(restored.conversation(far.id.hex)?.messages.filter { $0.id == draft.id }.count, 1)
        restored.watchChatsHidden = true
        defer { restored.watchChatsHidden = false; restored.unblock(far.id.hex) }
        XCTAssertEqual(restored.watchInbox(), .init(phone: .hidden))
        XCTAssertEqual(restored.answerWatch(.send(draft)).result, .unavailable)
        restored.watchChatsHidden = false
        restored.delete(far.id.hex)
        restored.open(far)
        XCTAssertEqual(restored.answerWatch(.send(draft)).result, .unavailable)
        restored.block(far.id, name: far.name)
        XCTAssertEqual(restored.answerWatch(.send(draft)).result, .unavailable)
        XCTAssertNil(restored.conversation(far.id.hex))
    }

    func testWatchHandoffNeverRetriesAChangedMessage() throws {
        var handoff = WatchHandoff()
        let draft = WatchSend(chat: UUID(), text: "Yes")
        XCTAssertTrue(handoff.begin(draft))
        XCTAssertFalse(handoff.begin(draft))
        handoff.uncertain(draft.id)
        XCTAssertFalse(handoff.begin(WatchSend(chat: draft.chat, text: "Yes")))
        XCTAssertTrue(handoff.begin(draft))
        handoff.finish(UUID(), result: .saved)
        XCTAssertTrue(handoff.sending)
        let line = WatchInbox.Line(id: draft.id, text: draft.text, date: .now, state: .waiting)
        let chat = WatchInbox.Chat(id: draft.chat, name: "Mia", verified: false, hops: nil, lines: [line])
        handoff.reconcile(.init(phone: .ready, chats: [chat]))
        XCTAssertEqual(handoff.completed?.id, draft.id)
        XCTAssertEqual(handoff.completed?.chat, draft.chat)
        XCTAssertNil(handoff.pending)
        XCTAssertFalse(handoff.sending)
        XCTAssertFalse(handoff.begin(.init(chat: draft.chat, text: "  ")))
        XCTAssertFalse(handoff.begin(.init(chat: draft.chat, text: String(repeating: "🎵", count: 129))))
        XCTAssertNil(WatchWire.decode(WatchRequest.self, from: Data(repeating: 1, count: 100_000)))
        XCTAssertNil(WatchWire.decode(WatchRequest.self, from: Data("invalid".utf8)))
    }

    func testWatchDraftsAreSeparateAndExpireWithAccess() {
        let first = WatchInbox.Chat(id: UUID(), name: "Sam", verified: false, hops: 0, lines: [])
        let second = WatchInbox.Chat(id: UUID(), name: "Mia", verified: true, hops: 1, lines: [])
        var handoff = WatchHandoff()
        handoff.edit("Still typing", in: first.id)
        handoff.edit("Outside", in: second.id)
        handoff.reconcile(.init(phone: .unavailable))
        XCTAssertEqual(handoff.drafts[first.id], "Still typing")
        let request = WatchSend(chat: second.id, text: "Outside")
        XCTAssertTrue(handoff.begin(request))
        handoff.edit("Do not replace", in: second.id)
        XCTAssertEqual(handoff.drafts[second.id], "Outside")
        handoff.finish(request.id, result: .saved)
        XCTAssertNil(handoff.drafts[second.id])
        handoff.resetAttempt()
        handoff.reconcile(.init(phone: .ready, chats: [first, second]))
        XCTAssertEqual(handoff.drafts[first.id], "Still typing")
        handoff.reconcile(.init(phone: .hidden))
        XCTAssertTrue(handoff.drafts.isEmpty)
    }

    func testWatchCannotCreateAConversationOrSendWhenSavingFails() async throws {
        let (model, far, _) = try await conversation()
        let before = model.conversation(far.id.hex)?.messages
        let unknown = WatchSend(chat: UUID(), text: "Hi")
        XCTAssertEqual(model.answerWatch(.send(unknown)).result, .unavailable)
        let chat = try XCTUnwrap(model.watchInbox().chats.first)
        let draft = WatchSend(chat: chat.id, text: "Do not send")
        try? FileManager.default.removeItem(at: database)
        try FileManager.default.createDirectory(at: database, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: database) }
        XCTAssertEqual(model.answerWatch(.send(draft)).result, .storageError)
        XCTAssertEqual(model.conversation(far.id.hex)?.messages, before)
    }
}
#endif
