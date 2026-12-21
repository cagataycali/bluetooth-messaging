import BluetoothMessaging
import CoreLocation
@testable import Mesh
import SwiftUI
import XCTest

/// Deliver a permission change on demand, independently of the simulator's location daemon.
private final class LocationProbe: CLLocationManager {
    private weak var receiver: CLLocationManagerDelegate?
    override var delegate: CLLocationManagerDelegate? {
        get { receiver }
        set { receiver = newValue }
    }
    private var status = CLAuthorizationStatus.notDetermined
    private(set) var reads = 0, prompts = 0, requests = 0
    override var authorizationStatus: CLAuthorizationStatus {
        reads += 1
        return status
    }
    override func requestWhenInUseAuthorization() { prompts += 1 }
    override func requestLocation() { requests += 1 }
    override func stopUpdatingLocation() {}
    override func stopUpdatingHeading() {}
    func report(_ value: CLAuthorizationStatus) {
        status = value
        receiver?.locationManagerDidChangeAuthorization?(self)
    }
}

@MainActor final class ModelTests: XCTestCase {
    private func until(_ what: String, within seconds: Double = 5, _ done: () -> Bool) async throws {
        for _ in 0..<Int(seconds * 50) where !done() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(done(), what)
    }
    override func setUp() async throws {
        UserDefaults.standard.set("Ada", forKey: "name")
        try? FileManager.default.removeItem(at: Files.root.appendingPathComponent("emergency.json"))
    }

    func testDemoStaysSeparateFromTheInbox() async throws {
        let model = AppModel(identity: { Identity() })
        let before = model.conversations
        try await RelayDemo.exchange()
        XCTAssertEqual(model.conversations, before)
        XCTAssertFalse(model.peers.values.contains { $0.name == "Sam" || $0.name == "Mia" })
    }

    func testOnlyNamesKnownRelays() {
        let me = Identity().id, sam = Identity().id, mia = Identity().id
        var web = Web(me: me, hops: [sam: 0, mia: 1], links: [.init(sam, mia)])
        XCTAssertEqual(WebLayout(web, radius: 160).path(to: mia, in: web), [])
        web.links.insert(.init(me, sam))
        let layout = WebLayout(web, radius: 160)
        XCTAssertEqual(layout.path(to: sam, in: web), [me, sam])
        XCTAssertEqual(layout.path(to: mia, in: web), [me, sam, mia])
    }

    func testNetworkAndDroppingAPeerDoNotStartLocationServices() {
        let finder = Finder {
            XCTFail("Browsing relays or blocking a peer should not consult Core Location")
            return CLLocationManager()
        }
        let peer = Identity().id
        finder.watch(false)
        finder.heard(peer, rssi: -50)
        XCTAssertNotNil(finder.bars(peer))
        finder.drop(peer)
        finder.drop(peer)
        XCTAssertNil(finder.theirs[peer])
        XCTAssertTrue(finder.sharing.isEmpty)
    }

    func testLocationPermissionUsesCurrentIntentWhenTheCallbackArrives() async throws {
        let manager = LocationProbe()
        let finder = Finder { manager }
        let peer = Identity().id
        finder.calling = true
        finder.locate(true)
        finder.share(with: peer, true)
        XCTAssertNotNil(finder.sharing[peer])
        XCTAssertEqual(manager.reads, 0)
        finder.drop(peer)
        finder.calling = false
        finder.locate(false)
        XCTAssertTrue(finder.sharing.isEmpty)
        manager.report(.denied)
        try await until("initial authorization reaches Finder") { finder.denied }
        manager.report(.notDetermined)
        try await until("permission reset reaches Finder") { !finder.denied }
        XCTAssertEqual(manager.prompts, 0)
        finder.locate(true)
        try await until("permission requested for the reopened map") { manager.prompts == 1 }
        manager.report(.denied)
        try await until("denial reaches the map") { finder.denied }
        finder.locate(false)
        XCTAssertEqual(manager.requests, 0)
    }

    func testPassivePlaceRefreshWaitsForPermissionWithoutPrompting() async throws {
        let manager = LocationProbe()
        let finder = Finder { manager }
        finder.refresh()
        finder.refresh()
        XCTAssertEqual(manager.reads, 0)
        XCTAssertEqual(manager.requests, 0)
        manager.report(.authorizedWhenInUse)
        try await until("one pending location request") { manager.requests == 1 }
        XCTAssertEqual(manager.prompts, 0)
        let fix = CLLocation(latitude: 37.3349, longitude: -122.009)
        finder.locationManager(manager, didUpdateLocations: [fix])
        try await until("position received while authorized") { finder.fix != nil }
        manager.report(.denied)
        try await until("permission revoked") { finder.denied }
        XCTAssertNil(finder.fix)
        finder.locationManager(manager, didUpdateLocations: [fix])
        await Task.yield()
        XCTAssertNil(finder.fix)
    }

    func testOnePeerCanHaveTwoSeparateDestinations() {
        let model = AppModel(identity: { Identity() }), peer = Identity().id
        model.selection = .program(peer)
        XCTAssertNil(model.visibleChat)
        model.delete(peer.hex)
        XCTAssertEqual(model.selection, .program(peer))
        model.selection = .chat(peer.hex)
        XCTAssertEqual(model.visibleChat, peer.hex)
        model.delete(peer.hex)
        XCTAssertNil(model.selection)
        model.selection = .program(peer)
        model.finder.heard(peer, rssi: -55)
        model.block(peer, name: "Lab")
        defer { model.unblock(peer.hex) }
        XCTAssertNil(model.selection)
        XCTAssertNil(model.finder.theirs[peer])
    }

    func testNameFitsAnAnnouncement() {
        XCTAssertEqual(limitedName(String(repeating: "🙌", count: 9)), String(repeating: "🙌", count: 8))
        XCTAssertEqual(limitedName(String(repeating: "a", count: 31) + "é"), String(repeating: "a", count: 31))
        XCTAssertEqual(limitedName("Me\nsh"), "Mesh")
        XCTAssertEqual(limitedName(String(repeating: "a", count: 100_000)), String(repeating: "a", count: 32))
    }

    func testFreedSlotGoesToAnotherConversation() async throws {
        try? FileManager.default.removeItem(at: Files.database)
        let model = AppModel(identity: { Identity() })
        try await until("finds people") { !model.peers.isEmpty }
        let mesh = try XCTUnwrap(model.mesh)
        let receiver = try XCTUnwrap(model.peers.keys.first)
        let offline = Identity().id
        let held = try (0..<32).map { try mesh.send(text: "held \($0)", to: offline) }
        model.send(text: "queued", to: receiver.hex)
        XCTAssertEqual(model.conversation(receiver.hex)?.messages.last?.state, .waiting)
        try mesh.cancel(transfer: held[0], with: offline, outgoing: true)
        model.handle(.failed(peer: offline, transfer: held[0], outgoing: true, reason: .timeout))
        XCTAssertEqual(model.conversation(receiver.hex)?.messages.last?.state, .sending)
        for x in held.dropFirst() { try mesh.cancel(transfer: x, with: offline, outgoing: true) }
        try await until("the queued message arrives") {
            model.conversation(receiver.hex)?.messages.first?.state == .delivered
        }
    }

    func testUnreadableHistorySurvivesAnAttemptToSave() throws {
        try FileManager.default.createDirectory(at: Files.root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: Files.database) }
        for text in ["[", "[{\"unknownSchema\":true}]"] {
            let original = Data(text.utf8)
            try original.write(to: Files.database)
            let model = AppModel(identity: { Identity() })
            XCTAssertNil(model.mesh)
            XCTAssertNotNil(model.startupError)
            model.saveNow()
            XCTAssertEqual(try Data(contentsOf: Files.database), original)
        }
    }

    func testStartsAfterTheFirstUnlock() async throws {
        try FileManager.default.createDirectory(at: Files.root, withIntermediateDirectories: true)
        let kept = try JSONEncoder().encode([Conversation(id: Conversation.publicID, name: "Everyone nearby", messages: [ChatMessage(mine: true, kind: .text, text: "Kept", state: .passed)])])
        try kept.write(to: Files.database)
        var locked = true
        let model = AppModel(identity: { if locked { throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecInteractionNotAllowed)) }; return Identity() })
        XCTAssertNil(model.mesh); XCTAssertEqual(model.startupError, "Unlock this phone once. Mesh then starts by itself.")
        model.saveNow()
        XCTAssertEqual(try Data(contentsOf: Files.database), kept, "the chats must survive a start without access to them")
        locked = false
        NotificationCenter.default.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        try await until("started") { model.mesh != nil }
        XCTAssertNil(model.startupError); XCTAssertEqual(model.conversation(Conversation.publicID)?.messages.first?.text, "Kept")
        try await until("finds people") { model.peers.count >= 2 }
    }

    /// A chat full of places once kept SwiftUI laying out for ever with large text, and the app was frozen.
    func testBlockedPeopleStaySilent() async throws {
        try? FileManager.default.removeItem(at: Files.database)
        UserDefaults.standard.removeObject(forKey: "blocked")
        UserDefaults.standard.set("Ada", forKey: "name")
        defer { UserDefaults.standard.removeObject(forKey: "blocked") }
        let model = AppModel(identity: { Identity() })
        try await until("finds people") { !model.peers.isEmpty }
        let p = try XCTUnwrap(model.peers.values.first)
        let say = MeshEvent.published(from: p.id, name: p.name, topic: AppModel.publicTopic, data: Data("Rude words".utf8), encrypted: false)
        let rude = { model.conversation(Conversation.publicID)?.messages.filter { $0.text == "Rude words" }.count ?? 0 }
        model.handle(say)
        XCTAssertEqual(rude(), 1)
        model.open(p)
        model.drafts[p.id.hex] = "Unsent"
        model.block(p.id, name: p.name)
        XCTAssertNil(model.drafts[p.id.hex])
        XCTAssertEqual(rude(), 0); XCTAssertNil(model.peers[p.id]); XCTAssertNil(model.conversation(p.id.hex)); XCTAssertNil(model.selection)
        model.handle(say); model.handle(.peerUpdated(p))
        XCTAssertEqual(rude(), 0); XCTAssertNil(model.peers[p.id])
        XCTAssertEqual(AppModel(identity: { Identity() }).blocked[p.id.hex], p.name, "stays blocked after a restart")
        model.unblock(p.id.hex)
        XCTAssertNotNil(model.peers[p.id])
        model.handle(say)
        XCTAssertEqual(rude(), 1)
    }
    func testSiriFindsPeople() {
        let ben = PersonEntity(id: "1", name: "Ben", note: ""), benno = PersonEntity(id: "2", name: "Benno", note: ""), other = PersonEntity(id: "3", name: "Ben", note: "No chat yet")
        XCTAssertEqual(PersonQuery.matching("ben", [ben, benno]).map(\.id), ["1"], "the exact name wins")
        XCTAssertEqual(PersonQuery.matching("Ben", [ben, benno, other]).map(\.id), ["1", "3"], "two with the same name: Siri has to ask")
        XCTAssertEqual(PersonQuery.matching("everyone", [ben]).map(\.id), [Conversation.publicID])
        XCTAssertEqual(NearbyIntent.words([]), "Mesh does not see anybody at the moment.")
        XCTAssertEqual(NearbyIntent.words([("Nora", 1), ("Ben", 0), ("Ada", 0)]), "Nearby: Ada and Ben. Through others: Nora.")
        XCTAssertEqual(NearbyIntent.words("ABCDEF".map { (String($0), 0) }), "Nearby: A, B, C, D, and 2 more.")
    }
    func testCompactActivityDistinguishesPracticeAndExpiredStatus() {
        let state = MeshActivity.ContentState(title: "Your call for help is running", detail: "Calling", phones: 3)
        let practice = MeshActivity.Presentation(kind: .practice, state: state, stale: false)
        let help = MeshActivity.Presentation(kind: .help, state: state, stale: false)
        XCTAssertNotEqual(practice.symbol, help.symbol)
        XCTAssertTrue(practice.compactLabel.contains("Practice"))
        XCTAssertEqual(practice.smallTitle, "Practice")
        XCTAssertEqual(practice.smallDetail, "Passed to 3 phones")
        for kind in [MeshActivity.Kind.help, .practice, .talk] {
            let stale = MeshActivity.Presentation(kind: kind, state: state, stale: true)
            XCTAssertNil(stale.phones)
            XCTAssertEqual(stale.title, "Status unavailable")
            XCTAssertTrue(stale.smallDetail.contains("Check iPhone"))
            XCTAssertFalse(stale.compactLabel.contains("running"))
        }
    }

    func testLockScreenAndLinks() async throws {
        try? FileManager.default.removeItem(at: Files.database)
        UserDefaults.standard.set("Ada", forKey: "name")
        let model = AppModel(identity: { Identity() })
        try await until("finds people") { !model.peers.isEmpty }
        let display = LiveDisplay(model)
        XCTAssertTrue(display.wanted().isEmpty)
        model.live.keepListening(Conversation.publicID, true)
        XCTAssertEqual(display.wanted()[Conversation.publicID]?.state.title, "Listening to everyone nearby")
        model.live.keepListening(Conversation.publicID, false)
        model.emergency.callForHelp(practice: true)
        XCTAssertEqual(display.wanted()["help"]?.attributes.kind, .practice)
        model.emergency.endCall()
        XCTAssertNil(display.wanted()["help"])
        model.open(link: MeshActivity(kind: .talk, since: Date(), chat: Conversation.publicID).link)
        XCTAssertEqual(model.selection, .chat(Conversation.publicID)); XCTAssertEqual(model.talkRoute, Conversation.publicID)
        model.talkRoute = nil; model.selection = nil
        model.open(link: URL(string: "mesh-app://talk/unknown")!); model.open(link: URL(string: "https://emergency")!)
        XCTAssertNil(model.talkRoute); XCTAssertNil(model.selection); XCTAssertNil(model.route)
        model.open(link: MeshActivity(kind: .help, since: Date()).link)
        XCTAssertEqual(model.route, .home)
    }
    func testOpensAChatFullOfPlaces() async throws {
        var chat = Conversation(id: String(repeating: "ab", count: 16), name: "Ben")
        for i in 0..<12 {
            chat.messages.append(ChatMessage(mine: i % 2 == 0, kind: .text, text: Place(latitude: 10 + Double(i) / 1000, longitude: 20, accuracy: 8, label: "Water tap").uri, state: .received))
            if i % 4 == 3 { chat.messages.append(ChatMessage(mine: true, kind: .text, text: "Call me", state: .delivered)) }
        }
        chat.messages.append(ChatMessage(mine: false, kind: .audio, state: .received, live: true))
        try FileManager.default.createDirectory(at: Files.root, withIntermediateDirectories: true)
        try JSONEncoder().encode([chat]).write(to: Files.database)
        defer { try? FileManager.default.removeItem(at: Files.database) }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for size in [DynamicTypeSize.large, .accessibility3, .accessibility5] {
            let model = AppModel(identity: { Identity() }), window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView: ChatListView().environment(model).environment(\.dynamicTypeSize, size))
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(300))
            let frozen = DispatchWorkItem { fatalError("frozen with text size \(size)") }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: frozen)
            model.selection = .chat(chat.id)
            try await Task.sleep(for: .seconds(2))
            frozen.cancel()
            window.isHidden = true
        }
    }

    func testLogLineHoldsNothingAboutPeople() {
        let begin = Date()
        var m = ChatMessage(mine: true, author: nil, authorName: "Ada", date: begin, kind: .image, fileName: "Secret.jpg", size: 184_320, state: .delivered)
        XCTAssertEqual(m.line(reach: "direct", now: begin + 14.21), "entry out photo 184320 delivered 14210 direct")
        m = ChatMessage(mine: false, date: begin, kind: .text, text: "Grüße", state: .received)
        XCTAssertEqual(m.line(reach: "everyone", now: begin), "entry in text 7 received 0 everyone")
    }

    func testPrivateMessageWaitsForTheRelay() async throws {
        let model = AppModel(identity: { Identity() })
        try await until("a person reachable through another device") { model.peers.values.contains { $0.hops == 1 } }
        let far = try XCTUnwrap(model.peers.values.first { $0.hops == 1 })
        let chat = far.id.hex
        model.handle(.peerDown(far.id))
        XCTAssertTrue(model.send(text: RelayDemo.question, to: chat))
        let queued = try XCTUnwrap(model.conversation(chat)?.messages.last)
        XCTAssertEqual(queued.state, .waiting)
        model.handle(.peerUp(far))
        try await until("the other device confirms the queued message") {
            model.conversation(chat)?.messages.first { $0.id == queued.id }?.state == .delivered
        }
    }

    func testPublicMessageWaitsForSomebody() async throws {
        let model = AppModel(identity: { Identity() })
        XCTAssertFalse(model.send(text: String(repeating: "\u{fc}", count: 161), to: Conversation.publicID)) // 322 bytes
        XCTAssertEqual(model.alert, "Public messages can be up to 320 bytes. Shorten this message to send it.")
        model.send(text: "Anybody there?", to: Conversation.publicID)
        let sent = { model.conversation(Conversation.publicID)?.messages.last }
        XCTAssertEqual(sent()?.state, .waiting); XCTAssertNil(sent()?.phones)
        try await until("goes out when somebody comes") { sent()?.state == .passed } // the demo peers come after 0.1 s
        XCTAssertEqual(sent()?.phones, 1, "one of the two is in our own range")
        model.send(text: "Hello", to: Conversation.publicID)
        XCTAssertEqual(sent()?.state, .passed)
        let n = try XCTUnwrap(model.published.last).number, somebody = try XCTUnwrap(model.peers.keys.first)
        model.handle(.passedOn(publication: n, neighbors: 2, to: somebody))
        XCTAssertEqual(sent()?.phones, 2, "one more phone took it")
        model.handle(.passedOn(publication: n &+ 1000, neighbors: 3, to: somebody))
        XCTAssertEqual(sent()?.phones, 2, "not ours, or too old")
    }

    func testDelayedRepliesOnlyCountForTheCurrentCall() throws {
        let emergency = Emergency()
        let caller = Identity().id, responder = Identity().id
        func call(_ kind: HelpCall.Kind, _ counter: UInt16, start: TimeInterval = 100) {
            let packet = HelpCall(kind: kind, since: Date(timeIntervalSince1970: start), counter: counter)
            emergency.received(HelpCall.topic, packet.encoded, from: caller, name: "Caller")
        }
        func reply(_ counter: UInt16) {
            let packet = HelpAnswer(kind: .onTheWay, caller: caller, counter: counter)
            emergency.received(HelpAnswer.topic, packet.encoded, from: responder, name: "Responder")
        }
        call(.practice, 65534)
        emergency.answer(caller, .read)
        XCTAssertTrue(emergency.isWaiting(.read, to: caller))
        call(.call, 65535) // same start second, different call
        XCTAssertFalse(emergency.isWaiting(.read, to: caller))
        call(.update, 0)
        reply(65534)
        reply(1)
        XCTAssertEqual(emergency.call(of: caller)?.answers.count, 0)
        reply(65535)
        XCTAssertEqual(emergency.call(of: caller)?.answers.count, 1)
        call(.call, 1, start: 200) // the end of the previous call was lost
        reply(0)
        XCTAssertEqual(emergency.call(of: caller)?.answers.count, 0)
        emergency.answer(caller, .read)
        call(.over, 2, start: 200)
        reply(1)
        XCTAssertEqual(emergency.call(of: caller)?.answers.count, 0)
        XCTAssertFalse(emergency.isWaiting(.read, to: caller))
    }

    func testPracticeCall() async throws {
        let model = AppModel(identity: { Identity() })
        model.emergency.callForHelp(practice: true)
        XCTAssertEqual(model.emergency.mine?.waiting, true); XCTAssertNil(model.emergency.mine?.phones)
        try await until("goes out when somebody comes") { model.emergency.mine?.phones == 1 }
        XCTAssertEqual(model.emergency.mine?.call.kind, .practice)
        let somebody = try XCTUnwrap(model.peers.keys.first), old = try XCTUnwrap(model.published.last).number
        model.handle(.passedOn(publication: old, neighbors: 2, to: somebody))
        XCTAssertEqual(model.emergency.mine?.phones, 2, "one more phone took it")
        model.emergency.edit { $0.needs = [.hurt] }; model.emergency.edit { $0.people = 2 }
        let before = try XCTUnwrap(model.emergency.mine).call.counter
        try await until("answers", within: 10) { model.emergency.mine?.answers.count == 3 }
        XCTAssertGreaterThan(try XCTUnwrap(model.emergency.mine).call.counter, before)
        XCTAssertEqual(model.emergency.mine?.call.people, 2); XCTAssertEqual(model.emergency.mine?.call.kind, .practice)

        // The call goes on after a restart of the app.
        let again = AppModel(identity: { Identity() })
        XCTAssertEqual(again.emergency.mine?.call.needs, [.hurt]); XCTAssertEqual(again.emergency.mine?.practice, true)
        try await until("repeats") { again.emergency.mine?.waiting == false }
        again.emergency.endCall(); model.emergency.endCall()
        XCTAssertNil(again.emergency.mine)
    }

    func testSoundRules() {
        let now = Date(), real = Emergency.Loud(date: now.addingTimeInterval(-60), practice: false), trial = Emergency.Loud(date: now.addingTimeInterval(-60), practice: true)
        XCTAssertTrue(Emergency.isLoud(practice: false, last: nil)); XCTAssertFalse(Emergency.isLoud(practice: false, last: real)); XCTAssertFalse(Emergency.isLoud(practice: true, last: real))
        XCTAssertTrue(Emergency.isLoud(practice: false, last: trial), "practice must not silence a real call"); XCTAssertFalse(Emergency.isLoud(practice: true, last: trial))
        XCTAssertTrue(Emergency.isLoud(practice: false, last: .init(date: now.addingTimeInterval(-3700), practice: false)))
    }
}
