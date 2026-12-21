#if targetEnvironment(simulator)
@testable import BluetoothMessaging
@testable import Mesh
import XCTest

@MainActor final class MutedWordsTests: XCTestCase {
    // A delayed save from a different simulated phone must never seed the next test.
    private let database = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")

    override func setUp() async throws {
        UserDefaults.standard.set("Ada", forKey: "name")
        UserDefaults.standard.removeObject(forKey: MutedWords.key)
        UserDefaults.standard.removeObject(forKey: "hideWatchChats")
        addTeardownBlock { [database] in try? FileManager.default.removeItem(at: database) }
    }
    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: MutedWords.key)
    }

    func testLiteralPhrasesAndPlaceLabels() {
        var list = MutedWords()
        XCTAssertFalse(list.matches("every message"))
        XCTAssertFalse(list.add("   \u{200b}"))
        XCTAssertTrue(list.add("  Café   time "))
        XCTAssertEqual(list.words, ["Café time"])
        XCTAssertEqual(list.problem(with: "CAFE TIME"), .duplicate)
        XCTAssertTrue(list.matches("It's ＣＡＦＥ\n\ttime!"))
        XCTAssertTrue(list.matches("CA\u{200b}FE times"))
        XCTAssertTrue(list.matches(Place(latitude: 10, longitude: 20, label: "Café time!").uri))
        XCTAssertFalse(list.matches("A café for later"))
        XCTAssertTrue(list.add("a.*b"))
        XCTAssertFalse(list.matches("alphabet"))
        XCTAssertTrue(list.matches("a.*b"))
        list.remove("Café time")
        XCTAssertFalse(list.matches("CAFE TIME"))
        XCTAssertEqual(list.problem(with: String(repeating: "a", count: 65)), .long)
    }

    func testPrivateEchoThroughRelayKeepsDeliveryButNoPreview() async throws {
        let model = AppModel(database: database, identity: { Identity() })
        for _ in 0..<150 where !model.peers.values.contains(where: { $0.hops == 1 }) {
            try await Task.sleep(for: .milliseconds(30))
        }
        let peer = try XCTUnwrap(model.peers.values.first { $0.hops == 1 }?.id)
        XCTAssertTrue(model.mutedWords.add("you said"))
        model.active = false
        model.send(text: "See you soon", to: peer.hex)
        for _ in 0..<150 where model.conversation(peer.hex)?.messages.last?.filtered != true {
            try await Task.sleep(for: .milliseconds(30))
        }
        let chat = try XCTUnwrap(model.conversation(peer.hex))
        let hidden = try XCTUnwrap(chat.messages.last)
        XCTAssertEqual(chat.messages.first?.state, .delivered)
        XCTAssertEqual(chat.messages.first?.text, "See you soon")
        XCTAssertEqual(hidden.filtered, true)
        XCTAssertEqual(hidden.text, "")
        XCTAssertEqual(hidden.author, peer)
        XCTAssertEqual(hidden.summary, "Message hidden")
        XCTAssertEqual(chat.unread, 0)
        XCTAssertFalse(chat.permitsReply(to: hidden.id))
        XCTAssertEqual(model.watchInbox().chats.first?.lines.map(\.text), ["See you soon"])
        model.saveNow()
        XCTAssertFalse(try String(contentsOf: database, encoding: .utf8).contains("You said:"))
        let restored = AppModel(database: database, identity: { Identity() })
        XCTAssertEqual(restored.mutedWords.words, ["you said"])
        restored.mutedWords.remove("you said")
        XCTAssertEqual(restored.conversation(peer.hex)?.messages.last?.filtered, true)
    }

    func testPublicFilterLeavesHistoryAndSafetyAlone() throws {
        let model = AppModel(database: database, identity: { Identity() }), peer = Identity().id
        defer {
            model.emergency.drop(peer)
            model.forgetNotification("sos:" + peer.hex)
        }
        func receive(_ topic: String, _ data: Data) {
            model.handle(.published(from: peer, name: "Mia", topic: topic, data: data, encrypted: false))
        }
        receive(AppModel.publicTopic, Data("trail yesterday".utf8))
        model.mutedWords.add("trail")
        receive(AppModel.publicTopic, Data("trail today".utf8))
        let chat = try XCTUnwrap(model.conversation(Conversation.publicID))
        XCTAssertEqual(chat.messages.first?.text, "trail yesterday")
        XCTAssertEqual(chat.messages.last?.authorName, "Mia")
        XCTAssertEqual(chat.messages.last?.filtered, true)
        XCTAssertEqual(chat.unread, 1)
        model.send(text: "trail", to: peer.hex)
        XCTAssertEqual(model.conversation(peer.hex)?.messages.last?.text, "trail")
        receive(HelpCall.topic, HelpCall(kind: .practice, counter: 1, text: "trail").encoded)
        XCTAssertEqual(model.emergency.call(of: peer)?.call.text, "trail")
        receive(SafeNotice.topic, SafeNotice(practice: true, text: "trail").encoded)
        XCTAssertEqual(model.conversation(peer.hex)?.messages.last?.safe?.text, "trail")
        model.mutedWords.remove("trail")
        receive(AppModel.publicTopic, Data("trail tomorrow".utf8))
        XCTAssertEqual(model.conversation(Conversation.publicID)?.messages.last?.text, "trail tomorrow")
    }

    func testIncomingTypingStopsImmediatelyAndResumesWhenListIsEmpty() {
        let model = AppModel(database: database, identity: { Identity() }), peer = Identity().id
        func type(_ text: String, sequence: UInt16) {
            model.handle(.stream(from: peer, StreamPacket(codec: .text, stream: 22, sequence: sequence, data: Data(text.utf8))))
        }
        type("Before", sequence: 1)
        XCTAssertEqual(model.live.typing[peer.hex]?.text, "Before")
        model.mutedWords.add("a phrase")
        XCTAssertNil(model.live.typing[peer.hex])
        type("a phra", sequence: 2)
        XCTAssertNil(model.live.typing[peer.hex])
        model.mutedWords.remove("a phrase")
        type("Now", sequence: 3)
        XCTAssertEqual(model.live.typing[peer.hex]?.text, "Now")
    }

    func testUnscannableTextDoesNotBecomeAnAttachment() throws {
        let model = AppModel(database: database, identity: { Identity() }), peer = Identity().id
        model.mutedWords.add("mute")
        for kind in [MessageKind.text, .file] {
            let url = Files.new("txt")
            defer { try? FileManager.default.removeItem(at: url) }
            try Data("mute".utf8).write(to: url)
            model.handle(.message(.init(from: peer, transfer: 7, kind: kind, mime: "text/plain", name: "name.txt",
                                        size: 4_194_305, payload: .file(url))))
            let msg = try XCTUnwrap(model.conversation(peer.hex)?.messages.last)
            XCTAssertEqual(msg.filtered == true, kind == .text)
            XCTAssertEqual(FileManager.default.fileExists(atPath: url.path), kind == .file)
            XCTAssertEqual(msg.url, kind == .text ? nil : url)
        }
    }
}
#endif
