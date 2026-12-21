import BluetoothMessaging
@testable import Mesh
import XCTest

final class ProgramTests: XCTestCase {
    private let lab = PeerID(String(repeating: "ab", count: 16))!
    private let other = PeerID(String(repeating: "cd", count: 16))!
    private let turn = "0123456789abcdef"
    private func packet(_ type: String, _ seq: Int, id: String? = nil) -> Data {
        Data(#"{"v":1,"type":"\#(type)","seq":\#(seq),"id":"\#(id ?? turn)","path":["\#(lab.hex)"],"text":"reply \#(seq)"}"#.utf8)
    }

    func testVoiceNeedsExplicitCapabilityAndTaggedAudio() throws {
        func supports(_ voice: String) -> Bool? {
            let data = Data(#"{"v":1,"name":"Tin","does":"Voice","voice":"\#(voice)"}"#.utf8)
            return ProgramInfo(from: lab, topic: "agents/" + lab.hex, data: data)?.openAIVoice
        }
        XCTAssertEqual(supports("other"), false)
        XCTAssertEqual(supports("openai-opus-v1"), true)
        let packet = StreamPacket(codec: .opus, flags: .start, stream: 42, sequence: 0, data: Data([1, 7]))
        let data = try ProgramInfo.voiceDatagram(packet)
        XCTAssertEqual(Array(data), [66, 84, 77, 86, 1, 2, 1, 1, 0, 42, 0, 0, 0, 1, 7])
        XCTAssertNil(StreamPacket(data))
    }

    func testProgramRecordingWaitsForASustainedHold() throws {
        let hello = Data(#"{"v":1,"name":"Test","does":"Voice","voice":"openai-opus-v1"}"#.utf8)
        let info = try XCTUnwrap(ProgramInfo(from: lab, topic: "agents/" + lab.hex, data: hello))
        let recording = ProgramRecording(info: info, photo: nil)
        XCTAssertFalse(recording.add([]))
        XCTAssertFalse(recording.add(Tone.samples(from: 0, count: ProgramRecording.minimumSamples - 1)))
        XCTAssertTrue(recording.add([0]))
        let first = expectation(description: "The first packet includes samples from mic startup")
        let output = Transmission(video: false) { packet in
            if packet.sequence == 0, !packet.flags.contains(.end), !packet.data.isEmpty { first.fulfill() }
        }
        recording.begin(output)
        wait(for: [first], timeout: 2)
        output.finish()
    }

    #if targetEnvironment(simulator)
    @MainActor private func withVoice(_ fixture: String, perform: (AppModel, ProgramInfo) async throws -> Void) async throws {
        let prefs = UserDefaults.standard
        let keys = ["program", "programVoice", "programMicrophone", "silent"]
        let old = keys.map { prefs.object(forKey: $0) }
        defer { for (key, value) in zip(keys, old) { prefs.set(value, forKey: key) } }
        for key in ["program", "programVoice", "silent"] { prefs.set(true, forKey: key) }
        prefs.set(fixture, forKey: "programMicrophone")
        let model = AppModel(identity: { Identity() })
        defer { model.live.close() }
        if model.name.isEmpty { model.finishSetup(name: "Ada") }
        for _ in 0..<300 where model.programs.available.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        let info = try XCTUnwrap(model.programs.available.values.first)
        XCTAssertTrue(model.programs.allow(info))
        model.live.open(info.id.hex, program: info)
        XCTAssertFalse(model.live.startProgramVoice(info, photo: nil), "Wait for a secure link before recording.")
        for _ in 0..<300 where model.live.programLink == .connecting { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.live.programLink, .ready)
        try await perform(model, info)
    }

    @MainActor func testMicrophonePermissionNeverSendsAndShortPressKeepsPhotoLocal() async throws {
        try await withVoice("ask") { model, info in
            let live = model.live
            let photo = Data([255, 216, 255, 217])
            XCTAssertEqual(live.programMicrophone.state, .needsAccess)
            XCTAssertFalse(live.startProgramVoice(info, photo: photo))
            live.programMicrophone.request()
            XCTAssertEqual(live.programMicrophone.state, .ready)
            XCTAssertFalse(live.talking)
            XCTAssertFalse(live.startTalking(), "A walkie-talkie gesture cannot start program speech.")
            XCTAssertTrue(live.startProgramVoice(info, photo: photo))
            try await Task.sleep(for: .milliseconds(80))
            live.stopTalking()
            try await Task.sleep(for: .milliseconds(160))
            XCTAssertNil(model.programs.exchanges[info.id])
            XCTAssertFalse(live.onAir)
        }
    }

    @MainActor func testMicrophoneFailureAndRetryNeverSendWithoutAFreshPress() async throws {
        try await withVoice("unavailable") { model, info in
            let live = model.live
            XCTAssertTrue(live.startProgramVoice(info, photo: Data([255, 216, 255, 217])))
            for _ in 0..<100 where live.talking { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(live.programMicrophone.state, .unavailable)
            XCTAssertFalse(live.startProgramVoice(info, photo: nil))
            live.programMicrophone.refresh()
            XCTAssertEqual(live.programMicrophone.state, .ready)
            XCTAssertFalse(live.talking)
            XCTAssertNil(model.programs.exchanges[info.id])
        }
    }

    @MainActor func testProgramVoiceRechecksDestinationAndVisibilityBeforeSending() async throws {
        try await withVoice("ready") { model, info in
            let peer = try XCTUnwrap(model.peers.keys.first { $0 != info.id })
            let hello = Data(#"{"v":1,"name":"Tin Station","does":"Test","voice":"openai-opus-v1"}"#.utf8)
            model.programs.announce(peer, topic: "agents/" + peer.hex, data: hello, reachable: true)
            let other = try XCTUnwrap(model.programs.available[peer])
            XCTAssertTrue(model.programs.allow(other))
            let live = model.live
            XCTAssertTrue(live.startProgramVoice(info, photo: Data([255, 216, 255, 217])))
            live.open(peer.hex, program: other)
            XCTAssertFalse(live.talking)
            XCTAssertFalse(live.startProgramVoice(info, photo: nil))
            live.close(program: info)
            XCTAssertTrue(live.showing(other), "A stale dismissal must not close the next screen.")
            live.visible = false
            live.visible = true
            for _ in 0..<300 where live.programLink == .connecting { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(live.startProgramVoice(other, photo: nil))
            live.visible = false
            XCTAssertFalse(live.startProgramVoice(other, photo: nil))
            live.visible = true
            try await Task.sleep(for: .milliseconds(180))
            XCTAssertTrue(model.programs.exchanges.isEmpty)
            XCTAssertFalse(live.talking)
        }
    }

    @MainActor func testVoiceStopsWhenHiddenAndCompletesCaptionsAfterDismissal() async throws {
        try await withVoice("ready") { model, info in
            let live = model.live
            XCTAssertTrue(live.startProgramVoice(info, photo: nil))
            for _ in 0..<75 where !live.onAir { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(live.onAir)
            try await Task.sleep(for: .milliseconds(250))
            live.visible = false
            XCTAssertFalse(live.talking)
            XCTAssertFalse(live.onAir)
            XCTAssertEqual(model.programs.exchanges[info.id]?.stage, .waiting)
            live.close(program: info)
            live.visible = true
            for _ in 0..<400 where model.programs.exchanges[info.id]?.active == true {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(model.programs.exchanges[info.id]?.stage, .answered)
            XCTAssertEqual(model.programs.exchanges[info.id]?.response, "Your voice came through **one relay**. The lab closes at six.")
            XCTAssertTrue(live.talkers.isEmpty)
            XCTAssertFalse(live.talking)
        }
    }
    #endif

    func testVoiceBindsPhotoAndCaptionToOneLiveRequest() throws {
        let hello = Data(#"{"v":1,"name":"Tin","does":"","voice":"openai-opus-v1","camera":"jpeg-v1","captions":"text-v1"}"#.utf8)
        let info = try XCTUnwrap(ProgramInfo(from: lab, topic: "agents/" + lab.hex, data: hello))
        XCTAssertTrue(info.camera && info.captions)
        let photo = Data(repeating: 255, count: ProgramExchange.photoLimit)
        let sound = StreamPacket(codec: .opus, flags: .start, stream: 42, sequence: 0, data: Data([1, 7]))
        let bytes = try ProgramInfo.voiceDatagram(sound, id: turn, photo: true)
        XCTAssertEqual(bytes.prefix(22), Data([66, 84, 77, 86, 2, 1]) + Data(turn.utf8))
        var call = ProgramExchange(id: turn, question: "Voice message", tell: false, transfer: 3,
                                   deadline: .now + .seconds(90), stage: .recording, photo: photo, voice: true)
        call.receipt(true)
        XCTAssertEqual(call.stage, .recording)
        call.released(hasAudio: true)
        XCTAssertEqual(call.stage, .waiting)
        XCTAssertEqual(call.speech(bytes)?.stream, 42)
        XCTAssertNil(call.speech(try ProgramInfo.voiceDatagram(sound)))
        XCTAssertNil(call.speech(try ProgramInfo.voiceDatagram(sound, id: "1123456789abcdef", photo: true)))
        XCTAssertNil(call.speech(try ProgramInfo.voiceDatagram(sound, id: turn, photo: false)))
        call.receive(packet("answer", 3), from: lab)
        XCTAssertEqual(call.stage, .answered)
        XCTAssertNil(call.speech(bytes))
        let request = try XCTUnwrap(ProgramExchange.packet(id: turn, from: lab, text: "", tell: false, photo: photo, voice: true))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
        XCTAssertEqual(object["type"] as? String, "voice-image")
        XCTAssertEqual(object["jpeg"] as? String, photo.base64EncodedString())
        XCTAssertNil(ProgramExchange.packet(id: turn, from: lab, text: "no", tell: true, photo: photo))
        XCTAssertNil(ProgramExchange.packet(id: turn, from: lab, text: "no", tell: false, photo: photo + Data([1])))
    }

    func testSendingPhotoOnlyTracksItsOwnReceiptAndNeverFinishesTheQuestion() {
        var call = ProgramExchange(id: turn, question: "What's here?", tell: false, transfer: 42,
                                   deadline: .now + .seconds(120), photo: Data([1, 2]))
        call.sent(transfer: 17, bytes: 9, size: 10)
        XCTAssertEqual(call.photoPercent, 0)
        call.sent(transfer: 42, bytes: 5, size: 10)
        call.sent(transfer: 42, bytes: 3, size: 10)
        XCTAssertEqual(call.photoPercent, 50)
        call.sent(transfer: 42, bytes: 10, size: 10)
        XCTAssertTrue(call.sendingPhoto)
        XCTAssertEqual(call.photoPercent, 99)
        var voice = call
        voice.voice = true
        voice.stage = .recording
        voice.released(hasAudio: true)
        XCTAssertTrue(voice.sendingPhoto)
        voice.receipt(false)
        XCTAssertEqual(voice.stage, .failed)
        XCTAssertFalse(voice.sendingPhoto)
        call.receipt(true)
        XCTAssertFalse(call.sendingPhoto)
        XCTAssertEqual(call.stage, .waiting)
        call.receive(packet("answer", 1), from: lab)
        XCTAssertEqual(call.stage, .answered)
    }

    @MainActor
    func testProgramAddressFormatsEveryDigitAndCopiesTheExactAddress() throws {
        let id = try XCTUnwrap(PeerID("0123456789abcdefedcba98765432100"))
        let copy = ProgramCopy.address(id)
        XCTAssertEqual(copy.displayValue, "0123 4567 89ab cdef\nedcb a987 6543 2100")
        XCTAssertEqual(copy.text, "btm:" + id.hex)
    }

    func testMarkdownParsesLiveBlocksAndDoesNotLoadExternalContent() {
        let blocks = ProgramBlock.parse("# Signals\n\n1. **Green**\n2. Red\n\n> Wait\n\n[Unsafe](file:///tmp/example) ![remote](https://example.org/image)\n\n~~~swift\nprint(1)")
        XCTAssertEqual(blocks.map(\.kind), [.heading(1), .paragraph, .paragraph, .paragraph, .paragraph, .code("swift")])
        guard blocks.count == 6 else { return }
        XCTAssertEqual(blocks[1].marker, "1.")
        XCTAssertEqual(String(blocks[1].text.characters), "Green")
        XCTAssertEqual(blocks[1].text.inlinePresentationIntent, .stronglyEmphasized)
        XCTAssertTrue(blocks[3].quote)
        XCTAssertTrue(blocks[4].text.runs.allSatisfy { $0.link == nil && $0.imageURL == nil })
        let table = ProgramBlock.parse("|A|B|\n|---|---|\n|🙂|4|")
        XCTAssertEqual(table.first?.rows.count, 2)
        XCTAssertEqual(table.first?.rows.last?.count, 2)
        XCTAssertEqual(ProgramBlock.parse("A **partial").count, 1)
    }

    @MainActor func testCameraEncodesOnlyABoundedJPEG() throws {
        let pixelBuffer = try XCTUnwrap(TestPicture.draw(10))
        let photo = try XCTUnwrap(ProgramPhoto.jpeg(XCTUnwrap(CGImage.from(pixelBuffer))))
        XCTAssertTrue(photo.starts(with: [255, 216]))
        XCTAssertLessThanOrEqual(photo.count, ProgramExchange.photoLimit)
        let request = try XCTUnwrap(ProgramExchange.packet(id: turn, from: lab, text: "What is this?", tell: false, photo: photo))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
        XCTAssertEqual(object["type"] as? String, "ask")
        XCTAssertEqual(object["jpeg"] as? String, photo.base64EncodedString())
    }

    @MainActor func testAnnouncementBeforeRouteWaitsForSamePeerAndExpires() {
        let programs = Programs()
        let now = ContinuousClock.now
        let data = Data(#"{"v":1,"name":"Lab","does":"Tin agent"}"#.utf8)
        func announce() {
            programs.announce(lab, topic: "agents/" + lab.hex, data: data, reachable: false, now: now)
        }
        announce()
        programs.connected(other)
        XCTAssertTrue(programs.available.isEmpty)
        programs.connected(lab, now: now + .seconds(40))
        XCTAssertEqual(programs.available[lab]?.name, "Lab")
        programs.forget(lab, mesh: nil)
        announce()
        programs.connected(lab, now: now + .seconds(120))
        XCTAssertTrue(programs.available.isEmpty)
        announce()
        programs.forget(lab, mesh: nil)
        programs.connected(lab)
        XCTAssertTrue(programs.available.isEmpty)
    }

    func testSignedAnnouncementMustMatchTopic() {
        let topic = "agents/" + lab.hex
        let bytes = Data(#"{"v":1,"name":"Workshop","does":"Tin agent"}"#.utf8)
        XCTAssertEqual(ProgramInfo(from: lab, topic: topic, data: bytes)?.name, "Workshop")
        XCTAssertNil(ProgramInfo(from: other, topic: topic, data: bytes))
        XCTAssertNil(ProgramInfo(from: lab, topic: topic, data: bytes + Data(count: 321)))
        XCTAssertNil(ProgramInfo(from: lab, topic: topic, data: Data()))
    }

    func testPrivateQuestionRequestsStreamingAndRejectsOversize() throws {
        let data = try XCTUnwrap(ProgramExchange.packet(id: turn, from: lab, text: "open?", tell: false))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["path"] as? [String], [lab.hex])
        XCTAssertEqual(json["stream"] as? Bool, true)
        XCTAssertEqual(json["type"] as? String, "ask")
        XCTAssertNil(ProgramExchange.packet(id: turn, from: lab, text: String(repeating: "ü", count: 8192), tell: false))
    }

    func testOnlyActiveSenderAndTurnCanAdvanceAReply() {
        var call = ProgramExchange(id: turn, question: "open?", tell: false, transfer: 1, deadline: .now + .seconds(30))
        call.receipt(true)
        XCTAssertEqual(call.stage, .waiting)
        call.receive(packet("progress", 3), from: lab)
        XCTAssertEqual(call.stage, .streaming)
        let first = call
        call.receipt(true)
        call.receive(packet("progress", 1), from: lab)
        call.receive(packet("answer", 4), from: other)
        call.receive(packet("answer", 4, id: "0000000000000000"), from: lab)
        call.receive(Data([0]), from: lab)
        XCTAssertEqual(call, first)
        call.receive(packet("answer", 5), from: lab)
        call.receive(packet("progress", 6), from: lab)
        call.receive(packet("error", 7), from: lab)
        XCTAssertEqual(call.stage, .answered)
        XCTAssertEqual(call.response, "reply 5")
    }

    func testLiveUTF8WindowSkipsMissingTokensAndIgnoresStalePackets() {
        var call = ProgramExchange(id: turn, question: "open?", tell: false, transfer: 1, deadline: .now + .seconds(30))
        func live(_ seq: UInt16, _ tail: String) -> StreamPacket {
            .init(codec: .text, stream: 0xcdef, sequence: seq, data: Data((turn + ":" + tail).utf8))
        }
        call.receive(live(0, "0000:Hi 🙂"))
        call.receive(live(2, "0003:🙂 there"))
        XCTAssertEqual(call.response, "Hi 🙂 there")
        let good = call
        call.receive(live(1, "0000:older"))
        call.receive(live(3, "001f:gap"))
        call.receive(live(4, "0003:conflicting text"))
        XCTAssertEqual(call, good)
        call.receive(packet("answer", 8), from: lab)
        call.receive(live(7, "0000:reply 8 late"))
        XCTAssertEqual(call.response, "reply 8")
        XCTAssertEqual(call.stage, .answered)
    }

    @MainActor func testProgramSharingFollowsCurrentIdentityAndCapabilities() throws {
        let programs = Programs()
        let text = Data(#"{"v":1,"name":"Lab","does":"Hours"}"#.utf8)
        let photo = Data(#"{"v":1,"name":"Lab","does":"Hours","camera":"jpeg-v1"}"#.utf8)
        func announce(_ peer: PeerID, _ data: Data) throws -> ProgramInfo {
            programs.announce(peer, topic: "agents/" + peer.hex, data: data, reachable: true)
            return try XCTUnwrap(programs.available[peer])
        }
        let first = try announce(lab, text)
        XCTAssertFalse(programs.allows(first))
        XCTAssertTrue(programs.allow(first))
        XCTAssertTrue(programs.allows(try announce(lab, text)))
        XCTAssertFalse(programs.allows(try announce(other, text)))
        let changed = try announce(lab, photo)
        XCTAssertNotEqual(changed.sessionID, first.sessionID)
        XCTAssertFalse(programs.allows(changed))
        XCTAssertFalse(programs.allow(first), "The old sheet no longer identifies the current program.")
        XCTAssertTrue(programs.allow(changed))
        programs.revoke(lab)
        XCTAssertFalse(programs.allows(changed))
        XCTAssertTrue(programs.allow(changed))
        programs.disconnected(lab, mesh: nil)
        let returned = try announce(lab, photo)
        XCTAssertNotEqual(returned.sessionID, changed.sessionID)
        XCTAssertFalse(programs.allows(returned))
        XCTAssertFalse(programs.allow(changed))
    }

    func testWatchProgramSharingRejectsUnapprovedOrReplacedDestination() {
        let session = UUID()
        var handoff = WatchHandoff()
        let draft = WatchSend(chat: session, text: "Opening hours?", note: false, programAddress: lab.hex)
        XCTAssertFalse(handoff.begin(draft))
        XCTAssertNil(handoff.pending)
        XCTAssertTrue(handoff.begin(draft, allowProgram: true))
        handoff.uncertain(draft.id)
        XCTAssertTrue(handoff.begin(draft), "Retry uses the same approved destination.")
        handoff.finish(draft.id, result: .saved)
        XCTAssertTrue(handoff.allows(.init(chat: session, text: "Thanks", note: true, programAddress: lab.hex)))
        XCTAssertFalse(handoff.begin(.init(chat: session, text: "Thanks", note: true, programAddress: other.hex)))
        XCTAssertFalse(handoff.begin(.init(chat: UUID(), text: "Thanks", note: true, programAddress: lab.hex)))
        XCTAssertFalse(handoff.begin(.init(chat: session, text: "Thanks", note: true), allowProgram: true))
        XCTAssertFalse(handoff.begin(.init(chat: session, text: "Personal", programAddress: lab.hex)))
        handoff.reconcile(.init(phone: .hidden))
        XCTAssertFalse(handoff.begin(draft))
    }

    @MainActor func testWatchProgramsRoundTripAndLimitPreview() throws {
        let long = String(repeating: "🙂", count: 300)
        let preview = AppModel.preview(long)
        XCTAssertTrue(preview.utf8.count <= 512 && preview.hasPrefix("…") && !preview.contains("�"))
        let draft = WatchSend(chat: UUID(), text: "Question", note: false, programAddress: lab.hex)
        let bytes = try XCTUnwrap(WatchWire.encode(WatchRequest.send(draft)))
        XCTAssertEqual(WatchWire.decode(WatchRequest.self, from: bytes), .send(draft))
    }

    func testWatchRecoversOnlyTheMatchingProgramRequest() throws {
        let draft = WatchSend(chat: UUID(), text: "Status?", note: false, programAddress: lab.hex)
        func update(_ address: String, _ request: UUID?) throws -> WatchInbox {
            let item = WatchInbox.Program(address: address, detail: "", question: draft.text,
                status: "Answering…", response: "The", busy: true, watchRequest: request)
            let chat = WatchInbox.Chat(id: draft.chat, name: "Station", verified: false, hops: 1, lines: [], program: item)
            let data = try XCTUnwrap(WatchWire.encode(WatchUpdate(inbox: .init(phone: .ready, programs: [chat]))))
            return try XCTUnwrap(WatchWire.decode(WatchUpdate.self, from: data)).inbox
        }
        var handoff = WatchHandoff()
        handoff.edit(draft.text, in: draft.chat)
        XCTAssertTrue(handoff.begin(draft, allowProgram: true))
        handoff.uncertain(draft.id)
        // An older companion, a previous identical question and a different
        // destination cannot acknowledge this send.
        for inbox in try [update(lab.hex, nil), update(lab.hex, UUID()), update(other.hex, draft.id)] {
            handoff.reconcile(inbox)
            XCTAssertEqual(handoff.pending, draft)
            XCTAssertEqual(handoff.drafts[draft.chat], draft.text)
            XCTAssertNil(handoff.completed)
        }
        handoff.reconcile(try update(lab.hex, draft.id))
        XCTAssertNil(handoff.pending)
        XCTAssertNil(handoff.drafts[draft.chat])
        XCTAssertEqual(handoff.completed?.id, draft.id)
        handoff.finish(draft.id, result: .unavailable)
        XCTAssertEqual(handoff.completed?.id, draft.id)
    }

    @MainActor func testWatchQuestionViaPhoneAndRelay() async throws {
        let prefs = UserDefaults.standard
        let before = prefs.object(forKey: "program")
        prefs.set(true, forKey: "program")
        defer { prefs.set(before, forKey: "program") }
        let model = AppModel(identity: { Identity() })
        if model.name.isEmpty { model.finishSetup(name: "Tester") }
        model.watchChatsHidden = false
        for _ in 0..<300 where model.programs.available.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        let info = try XCTUnwrap(model.programs.available.values.first)
        let oldChat = model.conversation(info.id.hex)
        XCTAssertEqual(model.peers[info.id]?.hops, 1)
        model.handle(.bluetooth(.on))
        let item = try XCTUnwrap(model.watchInbox().programs?.first)
        XCTAssertEqual(item.program?.address, info.id.hex)
        XCTAssertFalse(model.programs.send("When?", to: info.id, tell: false, model: model))
        XCTAssertFalse(model.programs.send("Note", to: info.id, tell: true, model: model))
        let unapproved = WatchRequest.send(.init(chat: item.id, text: "When?", note: false))
        XCTAssertEqual(model.answerWatch(unapproved).result, .invalid)
        let wrong = WatchRequest.send(.init(chat: item.id, text: "When?", note: false, programAddress: other.hex))
        XCTAssertEqual(model.answerWatch(wrong).result, .unavailable)
        XCTAssertNil(model.programs.exchanges[info.id])
        let draft = WatchSend(chat: item.id, text: "When?", note: false, programAddress: item.program?.address)
        let request = WatchRequest.send(draft)
        XCTAssertEqual(model.answerWatch(request).result, .saved)
        XCTAssertEqual(model.answerWatch(.refresh).inbox.chat(item.id)?.program?.watchRequest, draft.id)
        XCTAssertFalse(model.programs.allows(info), "The Watch never grants permission on the phone.")
        let first = model.programs.exchanges[info.id]?.id
        XCTAssertEqual(model.answerWatch(request).result, .saved)
        XCTAssertEqual(model.programs.exchanges[info.id]?.id, first)
        var previews = Set<String>()
        for _ in 0..<300 {
            if let call = model.programs.exchanges[info.id] {
                if call.stage == .answered { break }
                if call.stage == .streaming { previews.insert(model.watchInbox().programs?.first?.program?.response ?? "") }
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertGreaterThan(previews.count, 1)
        XCTAssertEqual(model.programs.exchanges[info.id]?.stage, .answered)
        XCTAssertEqual(model.programs.exchanges[info.id]?.response, "The lab is open until six.")
        XCTAssertEqual(model.watchInbox().chat(item.id)?.program?.watchRequest, draft.id)
        XCTAssertEqual(model.conversation(info.id.hex), oldChat)
        let media = Data(#"{"v":1,"name":"Tin Station","does":"Media","voice":"openai-opus-v1","camera":"jpeg-v1","captions":"text-v1"}"#.utf8)
        model.programs.announce(info.id, topic: "agents/" + info.id.hex, data: media, reachable: true)
        let replacement = try XCTUnwrap(model.programs.available[info.id])
        XCTAssertNotEqual(replacement.sessionID, info.sessionID)
        XCTAssertEqual(model.answerWatch(request).result, .unavailable, "Ignore old Watch requests after a change.")
        let photo = Data([1, 2, 3])
        XCTAssertFalse(model.programs.send("What is this?", to: info.id, tell: false, model: model, photo: photo))
        XCTAssertNil(model.programs.beginVoice(to: info.id, model: model, photo: photo))
        XCTAssertEqual(model.programs.exchanges[info.id]?.id, first)
        XCTAssertTrue(model.programs.allow(replacement))
        let voice = try XCTUnwrap(model.programs.beginVoice(to: info.id, model: model, photo: nil))
        model.programs.released(voice, hasAudio: false)
        model.watchChatsHidden = true
        defer { model.watchChatsHidden = false }
        XCTAssertNil(model.watchInbox().programs)
        let hidden = WatchRequest.send(.init(chat: replacement.sessionID, text: "When?", note: false, programAddress: info.id.hex))
        XCTAssertEqual(model.answerWatch(hidden).result, .unavailable)
    }

    func testHumanTypingDoesNotUseTheProgramChannel() {
        XCTAssertFalse(ProgramExchange.isProgramFrame(.init(codec: .text, stream: 1, sequence: 0, data: Data("typing…".utf8))))
        XCTAssertFalse(ProgramExchange.isProgramFrame(.init(codec: .text, flags: .end, stream: 1, sequence: 1)))
    }

    func testNotesAndExpiredQuestionsCannotTakeAnswers() {
        var call = ProgramExchange(id: turn, question: "open?", tell: false, transfer: 1, deadline: .now)
        call.receive(packet("answer", 1), from: lab)
        XCTAssertEqual(call.stage, .failed)
        var note = ProgramExchange(id: turn, question: "note", tell: true, transfer: 1, deadline: .now + .seconds(30))
        note.receive(packet("answer", 1), from: lab)
        note.receipt(true)
        XCTAssertEqual(note.stage, .delivered)
        XCTAssertEqual(note.response, "")
    }

    func testInterruptedReplyKeepsItsPreviewWithAnExplicitWarning() {
        var call = ProgramExchange(id: turn, question: "open?", tell: false, transfer: 1, deadline: .now + .seconds(120))
        call.receive(packet("progress", 1), from: lab)
        call.expire(now: call.deadline)
        XCTAssertEqual(call.stage, .failed)
        XCTAssertEqual(call.status, "Incomplete answer")
        XCTAssertNotNil(call.failure)
        call.receive(packet("answer", 2), from: lab)
        XCTAssertEqual(call.response, "reply 1")
    }
}
