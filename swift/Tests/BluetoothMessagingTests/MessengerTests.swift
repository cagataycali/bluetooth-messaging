@testable import BluetoothMessaging
import XCTest

final class MessengerTests: XCTestCase {
    private func make(_ name: String, _ o: MessengerOptions = .init(), on t: LoopbackTransport = .init()) throws -> (Messenger, LoopbackTransport) {
        let m = try Messenger(identity: Identity(), name: name, options: o, transport: t)
        m.start()
        return (m, t)
    }
    private func wait<T>(_ m: Messenger, _ pick: @escaping @Sendable (MeshEvent) -> T?) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { g in
            g.addTask { for await e in m.events { if let v = pick(e) { return v } }; throw CancellationError() }
            g.addTask { try await Task.sleep(nanoseconds: 20_000_000_000); throw MeshError.timeout }
            defer { g.cancelAll() }
            return try await g.next()!
        }
    }

    func testTextAcrossARelay() async throws {
        let (a, ta) = try make("a"), (_r, tr) = try make("relay"), (b, tb) = try make("b")
        LoopbackTransport.connect(ta, tr); LoopbackTransport.connect(tr, tb)
        let sent = try a.send(text: "héllo 👋", to: b.localID)
        let m = try await wait(b) { if case .message(let m) = $0 { return m }; return nil }
        XCTAssertEqual(m.text, "héllo 👋"); XCTAssertEqual(m.from, a.localID); XCTAssertEqual(m.transfer, sent)
        let d = try await wait(a) { if case .delivered(let p, let x) = $0 { return (p, x) }; return nil }
        XCTAssertEqual(d.0, b.localID); XCTAssertEqual(d.1, sent)
        XCTAssertEqual(a.peers.first { $0.id == b.localID }?.hops, 1)
        XCTAssertGreaterThan(_r.stats.forwarded, 0)
    }
    func testLoopbackCapacityAndReuse() async throws {
        let (hub, t) = try make("hub"), (extra, x) = try make("extra")
        let leaves = try (0..<12).map { try make("leaf-\($0)") }
        defer { hub.stop(); extra.stop(); leaves.forEach { $0.0.stop() } }
        for (_, leaf) in leaves { LoopbackTransport.connect(t, leaf) }
        LoopbackTransport.connect(t, x)
        LoopbackTransport.connect(x, t)
        XCTAssertEqual(extra.stats.links, 0)
        XCTAssertEqual(hub.stats.links, 12)
        leaves[0].0.stop()
        XCTAssertEqual(hub.stats.links, 11)
        LoopbackTransport.connect(x, t)
        let sent = try extra.send(text: "connected", to: hub.localID)
        let got = try await wait(hub) { if case .message(let m) = $0 { return m }; return nil }
        XCTAssertEqual(got.transfer, sent)
        XCTAssertEqual(got.from, extra.localID)
        XCTAssertEqual(hub.stats.links, 12)
    }
    func testSmallAttachmentsAreStoredBeforeDelivery() async throws {
        var o = MessengerOptions()
        o.downloads = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        o.storeDataAsFiles = true
        let (a, ta) = try make("a"), (b, tb) = try make("b", o)
        defer { a.stop(); b.stop(); try? FileManager.default.removeItem(at: o.downloads) }
        LoopbackTransport.connect(ta, tb)
        let bytes = Data([1, 2, 3])
        for kind in [MessageKind.file, .image, .data] {
            let sent = try a.send(bytes, kind: kind, name: "tiny.bin", to: b.localID)
            let ack = try await wait(a) { if case .delivered(_, let x) = $0 { return x }; return nil }
            XCTAssertEqual(ack, sent)
            let got = try await wait(b) { if case .message(let m) = $0 { return m }; return nil }
            guard case .file(let url) = got.payload else { return XCTFail("expected file") }
            XCTAssertEqual(try Data(contentsOf: url), bytes)
            XCTAssertEqual(url.pathExtension, "bin")
        }
        try FileManager.default.removeItem(at: o.downloads)
        for size in [30, 4096] {
            let sent = try a.send(Data(count: size), kind: .file, to: b.localID)
            let failed = try await wait(a) { e -> Bool? in
                switch e {
                case .failed(_, let x, true, _) where x == sent: return true
                case .delivered(_, let x) where x == sent: return false
                default: return nil
                }
            }
            XCTAssertTrue(failed)
        }
    }
    func testFile() async throws {
        let (a, ta) = try make("a"), (b, tb) = try make("b")
        LoopbackTransport.connect(ta, tb)
        let bytes = Data((0..<700_001).map { _ in UInt8.random(in: 0...255) })
        let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        try bytes.write(to: u)
        try a.send(file: u, kind: .image, mime: "image/jpeg", to: b.localID)
        let m = try await wait(b) { if case .message(let m) = $0 { return m }; return nil }
        guard case .file(let f) = m.payload else { return XCTFail() }
        XCTAssertEqual(try Data(contentsOf: f), bytes); XCTAssertEqual(f.pathExtension, "jpg"); XCTAssertEqual(m.kind, .image)
    }
    func testLongTextArrivesAsData() async throws {
        let (a, ta) = try make("a"), (b, tb) = try make("b"); LoopbackTransport.connect(ta, tb)
        let s = String(repeating: "lorem ipsum ", count: 500); try a.send(text: s, to: b.localID)
        let t = try await wait(b) { if case .message(let m) = $0 { return m.text }; return nil }
        XCTAssertEqual(t, s)
    }
    func testOfferNeedsConsent() async throws {
        var o = MessengerOptions(); o.autoAcceptLimit = 1000
        let (a, ta) = try make("a"), (b, tb) = try make("b", o); LoopbackTransport.connect(ta, tb)
        try a.send(Data(count: 5000), kind: .file, name: "x.bin", to: b.localID)
        let off = try await wait(b) { if case .offer(let o) = $0 { return o }; return nil }
        XCTAssertFalse(off.accepted); XCTAssertEqual(off.size, 5000); try b.reject(off)
        let why = try await wait(a) { if case .failed(_, _, true, let r) = $0 { return r }; return nil }
        XCTAssertEqual(why, .rejected)
    }
    func testPublish() async throws {
        let (a, ta) = try make("a"), (b, tb) = try make("b"); LoopbackTransport.connect(ta, tb)
        try b.subscribe("lab/*/temp")
        _ = try await wait(b) { if case .peerUp(let p) = $0 { return p }; return nil }
        try a.publish(Data("21.5".utf8), topic: "lab/one/temp")
        let p = try await wait(b) { if case .published(_, let n, let t, let d, _) = $0 { return (n, t, d) }; return nil }
        XCTAssertEqual(p.0, "a"); XCTAssertEqual(p.1, "lab/one/temp"); XCTAssertEqual(p.2, Data("21.5".utf8))
    }
    func testPosition() async throws {
        let (a, ta) = try make("a"), (b, tb) = try make("b"); LoopbackTransport.connect(ta, tb)
        _ = try await wait(a) { if case .peerUp(let p) = $0 { return p }; return nil }
        let sent = Position(fix: .init(latitude: 40.758, longitude: -73.9855, accuracy: 5), signal: -60)
        let repeating = Task { while !Task.isCancelled { try? a.send(sent, to: b.localID); try await Task.sleep(nanoseconds: 50_000_000) } }
        let got = try await wait(b) { if case .position(let f, let p) = $0, f == a.localID { return p }; return nil }
        repeating.cancel()
        XCTAssertEqual(got.fix!.latitude, 40.758, accuracy: 1e-6); XCTAssertEqual(got.signal, -60); XCTAssertFalse(got.stopped)
        let d = got.fix!.direction(to: .init(latitude: 40.768, longitude: -73.9855, accuracy: 5))
        XCTAssertEqual(d.distance, 1112, accuracy: 2); XCTAssertEqual(d.bearing, 0, accuracy: 0.1)
    }
    func testStreamPacket() throws {
        let p = StreamPacket(codec: .h264, flags: [.start, .keyFrame, .more], stream: 0xbeef, sequence: 65535, data: Data(repeating: 7, count: 312))
        let d = try p.encoded()
        XCTAssertEqual(d.count, 320); XCTAssertEqual(StreamPacket(d), p)
        XCTAssertEqual(StreamPacket(Data([9]) + d.dropFirst()), nil); XCTAssertNil(StreamPacket(Data())); XCTAssertNil(StreamPacket(Data("hello".utf8)))
        let slice = (Data([1, 2, 3]) + d).dropFirst(3); XCTAssertEqual(StreamPacket(slice), p) // a slice does not start at index 0
        let empty = StreamPacket(codec: .opus, flags: .end, stream: 1, sequence: 2); XCTAssertEqual(try StreamPacket(empty.encoded()), empty)
        XCTAssertThrowsError(try StreamPacket(codec: .text, stream: 1, sequence: 1, data: Data(count: 313)).encoded()) { XCTAssertEqual(($0 as? MeshError)?.code, -3) }
    }
    func testJitterBuffer() {
        var j = JitterBuffer(depth: 2)
        func p(_ i: UInt16, _ f: StreamPacket.Flags = []) -> StreamPacket { .init(codec: .opus, flags: f, stream: 1, sequence: i, data: Data([UInt8(truncatingIfNeeded: i)])) }
        XCTAssertEqual(j.pop(), .wait); j.push(p(1)); XCTAssertEqual(j.pop(), .wait); j.push(p(0, .start))
        XCTAssertEqual(j.pop(), .packet(Data([0]), .start)); XCTAssertEqual(j.pop(), .packet(Data([1]), []))
        for _ in 0..<3 { j.push(p(3, .end)) }
        XCTAssertEqual(j.pop(), .lost); XCTAssertEqual(j.pop(), .packet(Data([3]), .end)); XCTAssertEqual(j.pop(), .done)
    }
    /// Packets sent to one peer over a link that loses a tenth of its frames.
    func testStreamToOnePeer() async throws {
        var o = MessengerOptions(); o.announceInterval = 0.5
        let (a, ta) = try make("a", o, on: .init(loss: 0.1, delay: 0.001...0.02)), (b, tb) = try make("b", o, on: .init(loss: 0.1))
        LoopbackTransport.connect(ta, tb)
        _ = try await wait(a) { if case .peerUp(let p) = $0 { return p }; return nil }
        try? a.send(StreamPacket(codec: .control, stream: 0, sequence: 0), to: b.localID) // sets up encryption
        for m in [a, b] { _ = try await wait(m) { if case .secured = $0 { return true }; return nil } }
        for i in 0..<200 {
            let last = i == 199, p = StreamPacket(codec: .opus, flags: i == 0 ? .start : last ? .end : [], stream: 5, sequence: UInt16(i), data: Data(repeating: UInt8(i), count: 120))
            for _ in 0..<(last ? 20 : 1) { try a.send(p, to: b.localID) }
        }
        final class Got: @unchecked Sendable { var l: [StreamPacket] = [] }
        let got = Got(), from = a.localID
        let l = try await wait(b) { e -> [StreamPacket]? in
            guard case .stream(from, let p) = e, p.stream == 5 else { return nil }
            got.l.append(p)
            return p.flags.contains(.end) ? got.l : nil
        }
        XCTAssertLessThan(l.count, 200); XCTAssertGreaterThan(l.count, 100)
        XCTAssertEqual(l.map(\.sequence), l.map(\.sequence).sorted()); XCTAssertTrue(l.allSatisfy { $0.data == Data(repeating: UInt8($0.sequence), count: 120) })
    }
    /// Published packets reach b over a fast but lossy relay and a slow one, so some are missing and others
    /// come late and out of order. The jitter buffer has to play them in order and in time.
    func testStreamThroughTwoRelays() async throws {
        var o = MessengerOptions(); o.announceInterval = 0.5
        let (a, ta) = try make("a", o), (_fast, tf) = try make("fast", o, on: .init(loss: 0.2)), (_slow, ts) = try make("slow", o, on: .init(loss: 0.1, delay: 0.06...0.075)), (b, tb) = try make("b", o)
        for r in [tf, ts] { LoopbackTransport.connect(ta, r); LoopbackTransport.connect(r, tb) }
        try b.subscribe("live/*")
        _ = try await wait(b) { if case .peerUp(let p) = $0, p.id == a.localID { return p }; return nil }
        try await Task.sleep(nanoseconds: 300_000_000)
        let count = 150, step: UInt64 = 30_000_000 // relays pass on 5 KB of live voice a second, and drop what is more
        let sending = Task {
            for i in 0..<count {
                let last = i == count - 1, p = StreamPacket(codec: .opus, flags: i == 0 ? .start : last ? .end : [], stream: 9, sequence: UInt16(i), data: Data("\(i)".utf8))
                for _ in 0..<(last ? 10 : 1) { // more than a third of all packets get lost, and the end must arrive
                    try a.publish(p, topic: "live/public")
                }
                try await Task.sleep(nanoseconds: step)
            }
        }
        actor Player {
            var j = JitterBuffer(depth: 5), order: [UInt16] = [], played: [Int] = [], lost = 0
            func push(_ p: StreamPacket) { order.append(p.sequence); j.push(p) }
            func pop() -> Bool {
                switch j.pop() {
                case .packet(let d, _): played.append(Int(String(decoding: d, as: UTF8.self))!)
                case .lost: lost += 1
                case .wait: break
                case .done: return false
                }
                return true
            }
        }
        let player = Player()
        let receiving = Task { for await e in b.events { if case .published(_, _, "live/public", let d, _) = e, let p = StreamPacket(d) { await player.push(p) } } }
        var ticks = 0
        while await player.pop(), ticks < 2000 { ticks += 1; try await Task.sleep(nanoseconds: step) }
        try await sending.value; receiving.cancel()
        let order = await player.order, played = await player.played, lost = await player.lost
        print("sent \(count), arrived \(Set(order).count), out of order \(zip(order, order.dropFirst()).filter { $0 > $1 }.count), played \(played.count), concealed \(lost), last \(order.max() ?? 0), dropped by the relays \(_fast.stats.dropped) and \(_slow.stats.dropped)")
        XCTAssertNotEqual(order, order.sorted(), "the test should reorder")
        XCTAssertEqual(played, Array(Set(played)).sorted()); XCTAssertEqual(played.last, count - 1)
        XCTAssertGreaterThan(played.count, Set(order).count * 9 / 10, "most of what arrived was in time")
        withExtendedLifetime((_fast, _slow)) {}
    }
    /// A transport in which one side can lose a connection without the other side being told, as it happens over the radio.
    private final class Wire: LinkTransport, @unchecked Sendable {
        var host: LinkHost!, queue: DispatchQueue!, far: [Int: (Wire, Int)] = [:], mine: Set<Int> = [], closed: [Int] = [], gone: Set<Int> = [], opensAgain = true, asleep = false, ignored = 0, sent: (Data) -> Void = { _ in }
        func start(host: LinkHost, queue: DispatchQueue) { self.host = host; self.queue = queue }
        func stop() {}
        func flush(link: Int) { while let f = host.nextFrame(for: link) { sent(f); if let (w, l) = far[link], !w.asleep { w.queue.async { w.take(f, on: l, from: self, link) } } } }
        /// As in `CoreBluetoothTransport`: who writes to us without having a link gets a new one.
        func take(_ f: Data, on l: Int, from w: Wire, _ theirs: Int) {
            guard gone.contains(l) else { return host.received(f, on: l) }
            ignored += 1
            guard opensAgain, let new = host.linkUp(initiator: false, mtu: 185) else { return }
            gone.remove(l)
            far[new] = (w, theirs)
            w.queue.async { w.far[theirs] = (self, new) }
            host.received(f, on: new)
        }
        func close(link: Int) {
            closed.append(link)
            let other = far.removeValue(forKey: link)
            host.linkDown(link)
            if !mine.contains(link) { gone.insert(link); return } // as a peripheral we can only forget it
            if let (w, l) = other { w.queue.async { if w.far.removeValue(forKey: l) != nil { w.host.linkDown(l) } } }
        }
        func identified(link: Int, as peer: PeerID) {}
        static func connect(central a: Wire, _ b: Wire) -> (Int, Int) {
            let la = a.queue.sync { a.host.linkUp(initiator: true, mtu: 185)! }, lb = b.queue.sync { b.host.linkUp(initiator: false, mtu: 185)! }
            a.queue.sync { a.far[la] = (b, lb); a.mine.insert(la) }; b.queue.sync { b.far[lb] = (a, la) }
            return (la, lb)
        }
    }
    private func arrives(_ text: String, at m: Messenger) async -> Bool {
        let found = Task { for await e in m.events { if case .message(let r) = e, r.text == text { return true } }; return false }
        let end = Task { try await Task.sleep(for: .seconds(4)); found.cancel() }
        defer { end.cancel() }
        return await found.value
    }
    /// The peripheral forgets the link of a central that goes on writing, and then connects to it itself. The central now has two
    /// links and may prefer the one that only exists on its side.
    func testLinkThatOnlyOneSideKnows() async throws {
        for opensAgain in [false, true] {
            let ids = [Identity(), Identity()].sorted { $0.id.hex < $1.id.hex } // the lower ID keeps the link that it opened
            let wa = Wire(), wb = Wire(), a = try Messenger(identity: ids[0], name: "Mac", transport: wa), b = try Messenger(identity: ids[1], name: "iPhone", transport: wb)
            wb.opensAgain = opensAgain
            a.start(); b.start()
            let (_, lb) = Wire.connect(central: wa, wb)
            try b.send(text: "one", to: a.localID)
            let one = await arrives("one", at: a); XCTAssertTrue(one)
            wb.queue.sync { wb.far[lb] = nil; wb.gone.insert(lb); wb.host.linkDown(lb) }
            _ = Wire.connect(central: wb, wa)
            try await Task.sleep(for: .seconds(1))
            try b.send(text: "two", to: a.localID); try a.send(text: "three", to: b.localID)
            let two = await arrives("two", at: a), three = await arrives("three", at: b)
            print("MEASURED forgotten link, opened again: \(opensAgain): iPhone to Mac \(two), Mac to iPhone \(three), \(wb.queue.sync { wb.ignored }) frames without a link")
            if opensAgain { XCTAssertTrue(two); XCTAssertTrue(three) }
        }
    }
    /// A phone, linked to a Mac that passes on for a friend further away. All three live by a clock of our own.
    private final class Clock { var seconds = 1000.0, said: [Double] = [] } // said: when the phone announced itself
    private final class Pocket {
        let clock = Clock()
        let wires = [Wire(), Wire(), Wire()], phone: Messenger, mac: Messenger, friend: Messenger
        private var links: [(Wire, Int)] = []

        init() throws {
            let m = try zip(["phone", "mac", "friend"], wires).map { [clock] in try Messenger(identity: Identity(), name: $0, transport: $1) { UInt64(clock.seconds * 1e9) } }
            (phone, mac, friend) = (m[0], m[1], m[2])
            for x in m { x.start() }
            let (l1, l0) = Wire.connect(central: wires[1], wires[0]), (_, l2) = Wire.connect(central: wires[1], wires[2])
            links = [(wires[0], l0), (wires[1], l1), (wires[2], l2)]
            let me = phone.localID.raw
            wires[0].sent = { [clock] f in // first frame of an announcement of the phone itself
                if f.count > 22, f[0] & 0xA0 == 0x80, f[1] & 0x0F == 1, f[7] == me.b.0, f[8] == me.b.1 { clock.said.append(clock.seconds) }
            }
        }
        /// An empty frame changes nothing, but lets the messenger do what is due.
        private func poke(_ i: Int) { links[i].0.host.received(Data(), on: links[i].1) }
        func run(_ duration: Double) {
            let end = clock.seconds + duration
            while clock.seconds < end {
                clock.seconds += 0.05
                if wires[1].queue.sync(execute: { wires[1].far[links[1].1] == nil }) { // the Mac gave it up, and finds the phone again
                    let (m, p) = Wire.connect(central: wires[1], wires[0])
                    links[0].1 = p; links[1].1 = m
                }
                for i in 0..<3 { wires[i].queue.sync { poke(i) } }
            }
        }
        /// The phone does not run, and what is sent to it is lost.
        func sleep(_ duration: Double) {
            wires[0].queue.sync {
                wires[0].asleep = true
                let end = clock.seconds + duration
                while clock.seconds < end { clock.seconds += 0.5; for i in 1..<3 { wires[i].queue.sync { poke(i) } } }
                wires[0].asleep = false
            }
        }
        func knows(_ a: Messenger, _ b: Messenger) -> Bool { a.peers.contains { $0.id == b.localID } }
    }
    /// iOS suspends the app, and a write of somebody else wakes it for a moment. Others forget it if they hear nothing for 105 seconds.
    func testAnnouncesItselfInThePocket() throws {
        for awake in [1.0, 3, 10] {
            let p = try Pocket()
            p.run(10)
            p.clock.said = []
            let start = p.clock.seconds
            for _ in 0..<40 { p.sleep(30 - awake); p.run(awake) }
            let silence = zip([start] + p.clock.said, p.clock.said + [p.clock.seconds]).map { $1 - $0 }.max()!
            print("MEASURED in the pocket, awake \(Int(awake)) s of 30: \(p.clock.said.count) announcements in 20 minutes, longest silence \(Int(silence)) s")
            XCTAssertLessThan(silence, 61)
            XCTAssertTrue(p.knows(p.friend, p.phone))
        }
    }
    func testWakesUp() throws {
        for nap: Double in [20, 80, 600, 43_200] { for busy in [false, true] {
            let p = try Pocket(), inbox = Inbox(p.phone), outbox = Inbox(p.mac), name = "asleep \(Int(nap)) s, \(busy ? "receiving" : "idle")"
            p.run(10)
            XCTAssertTrue(p.knows(p.phone, p.friend), name)
            let x = busy ? try p.mac.send(Data(count: 300_000), kind: .file, to: p.phone.localID) : 0
            if busy { p.run(0.5) }
            p.sleep(nap)
            p.clock.said = []
            let woke = p.clock.seconds
            p.run(1)
            let first = (p.clock.said.first ?? .infinity) - woke, kept = p.knows(p.phone, p.friend)
            p.run(1)
            let back = p.knows(p.friend, p.phone)
            p.run(nap < 100 ? 60 : 200)
            let outcome = outbox.settle { $0.contains { if case .delivered(_, x) = $0 { return true }; if case .failed(_, x, _, _) = $0 { return true }; return false } || !busy }
            let complete = outcome.contains { if case .delivered(_, x) = $0 { return true }; return false }
            try p.friend.send(text: "awake?", to: p.phone.localID)
            p.run(20)
            let heard = inbox.settle { $0.contains { if case .message(let m) = $0 { return m.text == "awake?" }; return false } }.contains { if case .message(let m) = $0 { return m.text == "awake?" }; return false }
            print("MEASURED \(name): announced after \(String(format: "%.2f", first)) s, still knows the friend \(kept), friend knows the phone \(back)\(busy ? ", file complete \(complete)" : ""), new message arrives \(heard)")
            XCTAssertLessThan(first, 1, name) // at once, or as soon as there is a connection again
            XCTAssertTrue(kept && back && heard, name)
            if busy && nap < 100 { XCTAssertTrue(complete, name) }
        } }
    }
    func testOtherVersionIsReported() throws {
        for (version, newer) in [(1, false), (3, true)] {
            let wa = Wire(), wb = Wire(), a = try Messenger(identity: Identity(), name: "a", transport: wa), b = try Messenger(identity: Identity(), name: "b", transport: wb), inbox = Inbox(b)
            a.start(); b.start()
            let l = wb.queue.sync { wb.host.linkUp(initiator: false, mtu: 185)! }
            // An announcement of another version: only its first byte is understood.
            wb.queue.sync { wb.host.received(Data([0xC0, UInt8(version << 4 | 1)] + [UInt8](repeating: 7, count: 170)), on: l) }
            XCTAssertTrue(inbox.settle { $0.contains { if case .otherVersion(newer) = $0 { return true }; return false } }.contains { if case .otherVersion(newer) = $0 { return true }; return false })
            XCTAssertTrue(b.peers.isEmpty)
        }
    }
    func testPublishSaysHowManyTookIt() async throws {
        let (a, ta) = try make("a"), (b, tb) = try make("b"), (c, tc) = try make("c")
        try b.subscribe("**")
        XCTAssertEqual(try a.publish(Data("nobody".utf8), topic: "chat/public").passedTo, 0)
        LoopbackTransport.connect(ta, tb); LoopbackTransport.connect(ta, tc)
        for _ in 0..<200 where a.neighbors().count < 2 { try await Task.sleep(nanoseconds: 20_000_000) }
        // The longest call for help still fits as an urgent one.
        let call = HelpCall(kind: .practice, needs: .hurt, people: 200, injured: 100, since: Date(), counter: 1, battery: 50, next: 300, place: .init(latitude: 1, longitude: 1, accuracy: 5), floor: 3,
                            language: "en", text: String(repeating: "x", count: 500))
        XCTAssertLessThanOrEqual(call.encoded.count, 240)
        XCTAssertEqual(try a.publish(call.encoded, topic: HelpCall.topic, urgent: true).passedTo, 2)
        let got = try await wait(b) { if case .published(_, _, HelpCall.topic, let d, _) = $0 { return HelpCall(d) }; return nil }
        XCTAssertEqual(got.text.count, HelpCall.maxText)
        _ = c
    }
    /// Two devices connect before we publish, but have not said yet who they are.
    func testPassedOnWhenSomebodyShowsUp() throws {
        for urgent in [false, true] {
            let wires = [Wire(), Wire(), Wire()]
            let m = try zip(["a", "b", "c"], wires).map { try Messenger(identity: Identity(), name: $0, transport: $1) }, sender = Inbox(m[0]), readers = [Inbox(m[1]), Inbox(m[2])]
            for x in m { x.start(); try x.subscribe("**") }
            let here = wires[0].queue.sync { (wires[0].host.linkUp(initiator: true, mtu: 185)!, wires[0].host.linkUp(initiator: true, mtu: 185)!) }
            let first = try m[0].publish(Data("Hello".utf8), topic: "chat/public", urgent: urgent), second = try m[0].publish(Data("again".utf8), topic: "chat/public", urgent: urgent)
            XCTAssertEqual(first.passedTo, 0); XCTAssertNotEqual(first.number, second.number)
            for (w, l) in [(wires[1], here.0), (wires[2], here.1)] {
                let there = w.queue.sync { w.host.linkUp(initiator: false, mtu: 185)! }
                wires[0].queue.sync { wires[0].far[l] = (w, there) }; w.queue.sync { w.far[there] = (wires[0], l) }
                wires[0].queue.sync { wires[0].flush(link: l) }; w.queue.sync { w.flush(link: there) }
            }
            let totals = { (n: UInt32) in { (all: [MeshEvent]) in all.compactMap { if case .passedOn(n, let c, _) = $0 { return c }; return nil } } }
            XCTAssertEqual(totals(first.number)(sender.settle { totals(first.number)($0).count == 2 }), [1, 2])
            XCTAssertEqual(totals(second.number)(sender.settle { totals(second.number)($0).count == 2 }), [1, 2])
            for r in readers { // each reader gets each of them once
                let texts = { (all: [MeshEvent]) in all.compactMap { if case .published(_, _, _, let d, _) = $0 { return String(decoding: d, as: UTF8.self) }; return nil }.sorted() }
                XCTAssertEqual(texts(r.settle { texts($0).count >= 2 }), ["Hello", "again"])
            }
        }
    }
    /// Collects the events of a messenger.
    private final class Inbox: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [MeshEvent] = []
        init(_ m: Messenger) {
            let events = m.events
            Task { for await e in events { self.lock.withLock { self.all.append(e) } } }
        }
        /// The events are handed over by another thread, so give it up to two seconds.
        func settle(_ done: ([MeshEvent]) -> Bool) -> [MeshEvent] {
            for _ in 0..<200 { if done(lock.withLock { all }) { break }; usleep(10_000) }
            return lock.withLock { all }
        }
    }
    /// The central comes back before the peripheral has noticed that the first connection is gone.
    func testPeerComesBackOnANewLink() async throws {
        let wa = Wire(), wb = Wire(), a = try Messenger(identity: Identity(), name: "central", transport: wa), b = try Messenger(identity: Identity(), name: "peripheral", transport: wb)
        a.start(); b.start()
        let (la, lb) = Wire.connect(central: wa, wb)
        try b.send(text: "one", to: a.localID)
        let one = await arrives("one", at: a); XCTAssertTrue(one)
        wa.queue.sync { wa.far[la] = nil; wa.host.linkDown(la) }
        wb.queue.sync { wb.far[lb] = nil } // what b sends there is lost, and nobody tells it
        _ = Wire.connect(central: wa, wb)
        try a.send(text: "two", to: b.localID); try b.send(text: "three", to: a.localID)
        let two = await arrives("two", at: b); XCTAssertTrue(two, "from the central to the peripheral")
        let three = await arrives("three", at: a); XCTAssertTrue(three, "from the peripheral back to the central")
    }

    func testLinkThatTakesNoFramesIsGivenUp() {
        var t = CoreBluetoothTransport.Traffic()
        func checks(_ n: Int, waiting: Bool) -> [Bool] { (0..<n).map { _ in t.isStuck(waiting: waiting) } }
        XCTAssertFalse(checks(100, waiting: false).contains(true), "nothing to send")
        for _ in 0..<100 { t.went(); XCTAssertFalse(t.isStuck(waiting: true), "slow, but it goes on") }
        XCTAssertEqual(checks(5, waiting: true), [false, false, false, false, true], "ten seconds")
        t.went()
        XCTAssertEqual(checks(4, waiting: true), [false, false, false, false])
        XCTAssertFalse(t.isStuck(waiting: false)) // taken after all
        XCTAssertEqual(checks(4, waiting: true), [false, false, false, false], "counts from the start again")
    }
    /// Imitates Bluetooth: it takes ten frames, then says no, and calls when it takes frames again. Some of these calls get lost.
    private final class Radio {
        let queue = DispatchQueue(label: "radio")
        var taken = 0, room = 10, calls = 0, left: Int, swallow: (Int) -> Bool
        var outlet: CoreBluetoothTransport.Outlet!
        init(frames: Int, patience: Double, swallow: @escaping (Int) -> Bool) {
            left = frames
            self.swallow = swallow
            outlet = .init(queue: queue, patience: patience, isReady: { [unowned self] in room > 0 }, isWaiting: { [unowned self] in left > 0 },
                           next: { [unowned self] in left > 0 ? { self.left -= 1; return Data([1]) }() : nil },
                           write: { [unowned self] _ in
                               taken += 1
                               room -= 1
                               if room > 0 { return }
                               queue.asyncAfter(deadline: .now() + 0.01) { [weak self] in
                                   guard let self else { return }
                                   calls += 1
                                   if self.swallow(calls) { return }
                                   room = 10
                                   outlet.flush()
                               }
                           })
        }
        func wait(_ seconds: Double, until done: () -> Bool) -> Double {
            let start = Date()
            while !queue.sync(execute: done), -start.timeIntervalSinceNow < seconds { usleep(5000) }
            return -start.timeIntervalSinceNow
        }
    }
    func testLostReadyCall() {
        for lost in [false, true] {
            let r = Radio(frames: 200, patience: 1.5) { lost && $0 == 5 }
            r.queue.sync { r.outlet.flush() }
            let took = r.wait(5) { r.taken == 200 }, nudged = r.queue.sync { r.outlet.traffic.nudged }
            print("MEASURED one lost call: \(lost), 200 frames in \(String(format: "%.2f", took)) s, nudged \(nudged)")
            XCTAssertEqual(r.queue.sync { r.taken }, 200)
            XCTAssertEqual(nudged, lost ? 1 : 0)
            XCTAssertLessThan(took, 2.5)
        }
    }
    /// If nudging does not help, the link must still be given up.
    func testDeadLinkIsNudgedAndThenGivenUp() {
        let r = Radio(frames: 200, patience: 0.02) { _ in true }
        r.queue.sync { r.outlet.flush() }
        var stuck: [Bool] = []
        for _ in 0..<6 { // the first check only sees what went out before
            _ = r.wait(0.1) { false }
            stuck.append(r.queue.sync { r.outlet.traffic.isStuck(waiting: true) })
        }
        XCTAssertGreaterThan(r.queue.sync { r.outlet.traffic.nudged }, 2)
        XCTAssertEqual(stuck, [false, false, false, false, false, true])
    }
    func testSearchGoesOnInTheBackground() {
        let scan = CoreBluetoothTransport.shouldScan
        for phase in 0..<8 { for busy in [false, true] { for linked in [false, true] { XCTAssertTrue(scan(true, busy, linked, phase)) } } }
        XCTAssertFalse(scan(false, true, false, 0), "pauses for a transfer"); XCTAssertTrue(scan(false, false, false, 7))
        XCTAssertEqual((0..<8).filter { scan(false, false, true, $0) }, [0, 1], "a quarter of the time when connected")
    }

    /// Fixed bytes of the help formats. The tests of the Kotlin library check the same bytes.
    func testEmergencyFormats() throws {
        func bytes(_ s: String) -> Data { Data(stride(from: 0, to: s.count, by: 2).map { UInt8(s.dropFirst($0).prefix(2), radix: 16)! }) }
        let t = Date(timeIntervalSince1970: 1_797_000_000), here = Position.Fix(latitude: 48.1234567, longitude: 11.7654321, accuracy: 12, age: 30)
        let call = HelpCall(kind: .call, needs: [.hurt, .trapped, .cannotWalk], people: 3, injured: 1, since: t, counter: 7, battery: 41, next: 60, place: here, floor: -1, language: "de", text: "Keller, Treppe links. Wir klopfen.")
        XCTAssertEqual(call.encoded, bytes("11230301400b1c6b0700290601870eaf1c3143030778001e00ff64654b656c6c65722c20547265707065206c696e6b732e20576972206b6c6f7066656e2e"))
        let read = try XCTUnwrap(HelpCall(call.encoded)), p = try XCTUnwrap(read.place)
        XCTAssertEqual(p.latitude, 48.1234567, accuracy: 1e-7); XCTAssertEqual(p.longitude, 11.7654321, accuracy: 1e-7); XCTAssertEqual(p.accuracy, 12, accuracy: 0.11); XCTAssertEqual(p.age, 30)
        var same = read; same.place = here; XCTAssertEqual(same, call)
        let answer = HelpAnswer(kind: .onTheWay, caller: PeerID(String(repeating: "0", count: 32))!, counter: 7, minutes: 10, text: "Wir kommen von der Gartenseite")
        XCTAssertEqual(answer.encoded, bytes("120000000000000000000000000000000007000a576972206b6f6d6d656e20766f6e206465722047617274656e7365697465")); XCTAssertEqual(HelpAnswer(answer.encoded), answer)
        let safe = SafeNotice(time: t, battery: 64, language: "tr", text: "Okuldayız, Ada yanımda")
        XCTAssertEqual(safe.encoded, bytes("11400b1c6b40000000000000000000ffffffff74724f6b756c646179c4b17a2c204164612079616ec4b16d6461")); XCTAssertEqual(SafeNotice(safe.encoded), safe)
        let trial = SafeNotice(kind: .atShelter, time: nil, practice: true); XCTAssertEqual(SafeNotice(trial.encoded), trial)

        // Nothing known, and everything too big
        let empty = HelpCall(kind: .practice, counter: 65535); XCTAssertEqual(HelpCall(empty.encoded), empty); XCTAssertEqual(empty.encoded.count, 28)
        let big = HelpCall(kind: .update, people: 1000, injured: -3, counter: 0, battery: 120, next: 99999, floor: -500, language: "english", text: String(repeating: "👩‍🚒", count: 30))
        XCTAssertLessThanOrEqual(big.encoded.count, 148); let cut = try XCTUnwrap(HelpCall(big.encoded))
        XCTAssertEqual([cut.people, cut.injured, cut.battery, cut.floor], [254, 0, 100, -127]); XCTAssertEqual(cut.next, 2550); XCTAssertEqual(cut.text, String(repeating: "👩‍🚒", count: 10)); XCTAssertEqual(cut.language, "en")
        XCTAssertLessThanOrEqual(HelpAnswer(kind: .read, caller: answer.caller, counter: 1, text: String(repeating: "ü", count: 99)).encoded.count, 80)
        XCTAssertLessThanOrEqual(SafeNotice(text: String(repeating: "ü", count: 99)).encoded.count, 101)

        // Strangers send anything
        for d in [call.encoded, answer.encoded, safe.encoded] { for n in 0..<20 { XCTAssertNil(HelpCall(d.prefix(n))); XCTAssertNil(HelpAnswer(d.prefix(n))); XCTAssertNil(SafeNotice(d.prefix(n))) } }
        XCTAssertNil(HelpCall(Data([0x21]) + call.encoded.dropFirst()), "version 2"); XCTAssertNil(HelpCall(Data([0x10]) + call.encoded.dropFirst())); XCTAssertNil(HelpCall(Data([0x16]) + call.encoded.dropFirst()))
        var wild = call.encoded; wild.replaceSubrange(13..<17, with: [255, 255, 255, 127]); XCTAssertNotNil(HelpCall(wild)); XCTAssertNil(HelpCall(wild)?.place, "no such latitude, but the call still counts")
        XCTAssertEqual(HelpCall(call.encoded.prefix(28) + [0xff, 10, 65])?.text, "\u{FFFD} A")
        XCTAssertEqual(HelpCall((Data([9]) + call.encoded).dropFirst()), HelpCall(call.encoded), "a slice")
        for _ in 0..<2000 { let d = Data((0..<Int.random(in: 0...160)).map { _ in UInt8.random(in: 0...255) }); _ = HelpCall(d); _ = HelpAnswer(d); _ = SafeNotice(d) }
    }

    func testHelpCallRepeats() {
        func times(_ battery: Int?, until end: Double) -> [Double] { var t = 0.0, all = [0.0]; while t < end { t += HelpCall.pause(after: t, battery: battery); all.append(t) }; return all }
        XCTAssertEqual(Array(times(80, until: 1300).prefix(5)), [0, 10, 30, 90, 150]); XCTAssertEqual(times(80, until: 1300).suffix(4), [630, 930, 1230, 1530])
        XCTAssertEqual(times(19, until: 2000).suffix(3), [630, 1530, 2430]); XCTAssertEqual(times(5, until: 2000).suffix(2), [630, 2430]); XCTAssertEqual(times(nil, until: 700).last, 930)
    }

    func testPracticeAndRealCalls() {
        func c(_ k: HelpCall.Kind, _ n: UInt16, _ since: Double) -> HelpCall { HelpCall(kind: k, since: Date(timeIntervalSince1970: since), counter: n) }
        // Practice never replaces or ends a real call, however new it is ...
        XCTAssertFalse(c(.practice, 9, 200).counts(after: c(.call, 5, 100))); XCTAssertFalse(c(.practice, 9, 200).counts(after: c(.batteryEmpty, 5, 100)))
        XCTAssertFalse(c(.over, 10, 200).counts(after: c(.update, 5, 100)), "the end of a practice that started later")
        XCTAssertTrue(c(.practice, 9, 200).counts(after: c(.call, 5, 100), ended: true))
        // ... and a real call always replaces practice, even if it looks older.
        for k in [HelpCall.Kind.call, .update, .batteryEmpty] { for ended in [false, true] { XCTAssertTrue(c(k, 1, 50).counts(after: c(.practice, 9, 200), ended: ended)) } }

        XCTAssertTrue(c(.call, 1, 1).counts(after: nil)); XCTAssertTrue(c(.practice, 1, 1).counts(after: nil)); XCTAssertFalse(c(.over, 1, 1).counts(after: nil))
        XCTAssertTrue(c(.update, 6, 100).counts(after: c(.call, 5, 100))); XCTAssertFalse(c(.update, 5, 100).counts(after: c(.call, 5, 100))); XCTAssertFalse(c(.update, 4, 100).counts(after: c(.call, 5, 100)))
        XCTAssertTrue(c(.update, 0, 100).counts(after: c(.call, 65535, 100))); XCTAssertTrue(c(.call, 1, 300).counts(after: c(.call, 70, 100)), "the app was installed again")
        XCTAssertTrue(c(.over, 6, 100).counts(after: c(.call, 5, 100))); XCTAssertTrue(c(.over, 6, 100).counts(after: c(.practice, 5, 100)))
        XCTAssertFalse(c(.update, 5, 100).counts(after: c(.call, 6, 100), ended: true), "late messages do not bring an ended call back")
    }

    func testPlace() throws {
        let p = Place(latitude: 41.00824, longitude: 28.97836, accuracy: 8, label: "Meeting point")
        XCTAssertEqual(p.uri, "geo:41.00824,28.97836;u=8;label=Meeting%20point"); XCTAssertEqual(Place(p.uri), p)
        // Limits and signs
        XCTAssertEqual(Place(latitude: -90, longitude: -180).uri, "geo:-90.00000,-180.00000"); XCTAssertEqual(Place("geo:-90.00000,180.00000"), Place(latitude: -90, longitude: 180))
        XCTAssertEqual(Place(latitude: -33.8567844, longitude: 151.2152967).uri, "geo:-33.856784,151.215297"); XCTAssertEqual(Place(latitude: -0.0000001, longitude: 0).uri, "geo:0.00000,0.00000")
        for bad in ["geo:90.00001,0.00000", "geo:-90.1,0", "geo:0,180.00001", "geo:0,-181", "geo:", "geo:1", "geo:1,", "geo:,1", "geo:1,2,3,4", "geo:1e1,2", "geo:nan,2", "geo:+1,2", "geo:0x1,2",
                    "geo:1,2 ", " geo:1,2", "geo:1,2\n", "geo:1,2 see you there", "Look: geo:1,2", "geo:1,2;", "geo:1,2;u=-1", "geo:1,2;u=x", "geo:1,2;label=%zz", "geo:1,2;label=%ff", "geo:1,2;label=two words",
                    "geo:1,2;crs=moon", "geo:1,2;label=" + String(repeating: "a", count: 61), "http://1,2", "", "geo"] { XCTAssertNil(Place(bad), bad) }
        // Read more than we write
        XCTAssertEqual(Place("geo:48.2010,16.3695,183"), Place(latitude: 48.201, longitude: 16.3695)); XCTAssertEqual(Place("GEO:1.5,2;CRS=WGS84;U=3.5;new=thing;flag"), Place(latitude: 1.5, longitude: 2, accuracy: 3.5))
        // Labels
        for l in ["Çeşme ☕️", "👩‍🚒 fire point", "100% a;b=c&d", "집합 장소"] { let q = Place(latitude: 1, longitude: 2, label: l); XCTAssertEqual(Place(q.uri), q); XCTAssertTrue(q.uri.utf8.allSatisfy { $0 < 128 }) }
        let long = Place(latitude: -89.123456, longitude: -179.123456, accuracy: 99999, label: String(repeating: "👩‍🚒", count: 20)), cut = try XCTUnwrap(Place(long.uri))
        XCTAssertEqual(cut.label, String(repeating: "👩‍🚒", count: 5), "cut between characters"); XCTAssertLessThanOrEqual(long.uri.utf8.count, 320, "fits a public message")
        XCTAssertEqual(Place("geo:1,2;label=a%0Ab%07")?.label, "a b"); XCTAssertEqual(Place(latitude: 1, longitude: 2, label: " \n ").uri, "geo:1.00000,2.00000")
        XCTAssertEqual(p.fix.direction(to: Place(latitude: 41.01824, longitude: 28.97836).fix).distance, 1112, accuracy: 2)
    }
    func testIDs() throws {
        let i = Identity(); XCTAssertEqual(Identity(seed: i.seed)!.id, i.id); XCTAssertNil(PeerID("nope")); XCTAssertNil(Identity(seed: Data()))
        XCTAssertEqual(try JSONDecoder().decode([PeerID].self, from: JSONEncoder().encode([i.id])), [i.id])
    }
}
extension MeshError { static var timeout: Error { NSError(domain: "test timeout", code: 1) } }
