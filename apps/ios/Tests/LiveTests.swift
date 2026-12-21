import AVFoundation
import BluetoothMessaging
@testable import Mesh
import XCTest

/// Voice, video and layout without a microphone, a camera or a radio. The printed figures are the measurements.
final class LiveTests: XCTestCase {
    private func pair(_ ta: LoopbackTransport, _ tb: LoopbackTransport) async throws -> (Messenger, Messenger) {
        var o = MessengerOptions(); o.announceInterval = 0.5
        let a = try Messenger(identity: Identity(), name: "a", options: o, transport: ta), b = try Messenger(identity: Identity(), name: "b", options: o, transport: tb)
        a.start(); b.start(); LoopbackTransport.connect(ta, tb)
        for await e in a.events { if case .peerUp = e { break } }
        try? a.datagram(Data(), to: b.localID)
        for m in [a, b] { for await e in m.events { if case .secured = e { break } } }
        return (a, b)
    }

    // MARK: Voice

    func testVoiceRateAndLoss() {
        var sender = VoiceSender()
        var packets = (0..<500).flatMap { sender.add(Tone.samples(from: $0 * 320, count: 320)) }
        packets.append(sender.finish())
        let bytes = packets.reduce(0) { $0 + $1.data.count + 8 }
        print("MEASURED voice: \(packets.count) packets in 10 s, \(bytes * 8 / 10_000) kbit/s with stream headers, largest \(packets.map(\.data.count).max()!) bytes")
        XCTAssertEqual(packets.count, 167); // 500 frames, three at a time
        XCTAssertEqual(packets.first!.flags, .start); XCTAssertEqual(packets.last!.flags, .end)
        XCTAssertTrue((12_000...22_000).contains(bytes * 8 / 10))

        let r = VoiceReceiver(stream: sender.stream)
        var sound: [Float] = []
        for (i, p) in packets.enumerated() {
            if i % 10 != 7 { r.push(p) }
            if i >= 3, case .samples(let s) = r.next() { sound += s }
        }
        while case .samples(let s) = r.next() { sound += s }
        XCTAssertEqual(r.next(), .done); XCTAssertEqual(r.concealed, 16)
        XCTAssertEqual(Double(sound.count), 10 * 16000, accuracy: 1200)
        let tail = Array(sound.suffix(32000).prefix(16000)), rms = (tail.reduce(0) { $0 + $1 * $1 } / 16000).squareRoot()
        let wanted = Tone.samples(from: 128_000, count: 16000), real = (wanted.reduce(0) { $0 + $1 * $1 } / 16000).squareRoot()
        XCTAssertEqual(rms, real, accuracy: real * 0.35)
    }
    func testDamagedVoiceIsHarmless() {
        let d = OpusDecoder()
        for n in 0..<300 { _ = d.decode(Data((0..<n % 60).map { _ in UInt8.random(in: 0...255) })) }
        let r = VoiceReceiver(stream: 1)
        for i in 0..<60 {
            r.push(StreamPacket(codec: .opus, stream: 1, sequence: UInt16(i), data: Data((0..<Int.random(in: 0...312)).map { _ in UInt8.random(in: 0...255) })))
            _ = r.next()
        }
    }
    /// From the sample leaving the source to the sample entering the mixer, through two nodes and the real player.
    func testVoiceDelay() async throws {
        UserDefaults.standard.set(true, forKey: "silent")
        defer { UserDefaults.standard.removeObject(forKey: "silent") }
        for (label, delay) in [("instant link", 0.0...0.0), ("link with 20 to 60 ms", 0.02...0.06)] {
            let (a, b) = try await pair(.init(delay: delay), .init())
            let pipe = AudioPipe()
            pipe.open()
            try await Task.sleep(for: .seconds(0.5))
            final class Heard: @unchecked Sendable { let lock = NSLock(); var at: Double? }
            let heard = Heard()
            func seconds(_ host: UInt64) -> Double { AVAudioTime.seconds(forHostTime: host) }
            pipe.node!.installTap(onBus: 0, bufferSize: 256, format: nil) { buffer, time in
                let s = Voice.samples(buffer)
                guard let i = s.firstIndex(where: { abs($0) > 0.1 }) else { return }
                heard.lock.withLock { if heard.at == nil { heard.at = seconds(time.hostTime) + Double(i) / buffer.format.sampleRate } }
            }
            let receiving = Task {
                var known = false
                for await e in b.events { if case .stream(_, let p) = e { if !known { known = true; pipe.play(VoiceReceiver(stream: p.stream)) }; pipe.push(p) } }
            }
            // Half a second of silence, then a burst, 20 ms at a time as a microphone delivers it.
            var sender = VoiceSender(), burst = 0.0
            let start = seconds(mach_absolute_time())
            for i in 0..<60 {
                let due = start + Double(i + 1) * 0.02 // a block is complete when its last sample was taken
                try await Task.sleep(for: .seconds(max(0, due - seconds(mach_absolute_time()))))
                if i == 25 { burst = due - 0.02 }
                for p in sender.add((0..<320).map { i < 25 ? 0 : Float(0.5 * sin(Double($0) * 0.4)) }) { try a.send(p, to: b.localID) }
            }
            for _ in 0..<3 { try a.send(sender.finish(), to: b.localID) }
            try await Task.sleep(for: .seconds(0.6))
            receiving.cancel(); pipe.node?.removeTap(onBus: 0); pipe.close()
            let d = try XCTUnwrap(heard.lock.withLock { heard.at }) - burst
            print("MEASURED voice delay, \(label): \(Int(d * 1000)) ms")
            XCTAssertLessThan(d, 0.5); XCTAssertGreaterThan(d, 0.06)
        }
    }

    // MARK: Video

    /// A picture with the noise of a real camera.
    private func noisy(_ n: Int, _ noise: Int = 8) -> CVPixelBuffer {
        let b = TestPicture.draw(n)!
        CVPixelBufferLockBaseAddress(b, [])
        let p = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(b)
        var x = UInt32(n) &* 7919 | 1
        for y in 0..<320 { for i in 0..<240 * 4 { x ^= x << 13; x ^= x >> 17; x ^= x << 5; p[y * row + i] = UInt8(clamping: Int(p[y * row + i]) + Int(x % UInt32(2 * noise + 1)) - noise) } }
        CVPixelBufferUnlockBaseAddress(b, [])
        return b
    }
    func testVideoOverTheMesh() async throws {
        let (a, b) = try await pair(.init(), .init())
        final class Count: @unchecked Sendable { let lock = NSLock(); var frames = 0, profile: UInt8?, keys: [Int] = [], bytes = 0, shown = 0, last: CGImage? }
        let c = Count()
        let receiving = Task {
            var assembler = FrameAssembler(), decoder = VideoDecoder(), stream: UInt16?
            for await e in b.events {
                guard case .stream(_, let p) = e else { continue }
                if stream != p.stream { stream = p.stream; assembler = FrameAssembler(); decoder = VideoDecoder() }
                guard let f = assembler.add(p) else { continue }
                XCTAssertTrue(decoder.decode(f) { i in c.lock.withLock { c.shown += 1; c.last = CGImage.from(i) } })
            }
        }
        for (label, draw) in [("test picture", { TestPicture.draw($0)! }), ("with camera noise", { self.noisy($0) })] as [(String, (Int) -> CVPixelBuffer)] {
            c.lock.withLock { c.frames = 0; c.keys = []; c.bytes = 0; c.shown = 0 }
            let encoder = VideoEncoder(bitRate: 60_000), queue = DispatchQueue(label: "t"), sender = VideoSender { try a.send($0, to: b.localID) }
            let pictures = (0..<100).map(draw)
            var before = rusage(); getrusage(RUSAGE_SELF, &before)
            let t0 = Date()
            for (i, p) in pictures.enumerated() {
                _ = encoder.encode(p, at: CMTime(value: Int64(i), timescale: 10), key: i == 0) { f, key in
                    guard let f else { return }
                    queue.sync { c.lock.withLock { c.frames += 1; c.bytes += f.count; if key { c.keys.append(f.count); c.profile = AnnexB.units(f).first?.dropFirst().first } }; sender.add(f, key: key) }
                }
                try await Task.sleep(for: .seconds(max(0, Double(i + 1) * 0.1 - Date().timeIntervalSince(t0)))) // real time
            }
            try await Task.sleep(for: .seconds(0.3))
            var after = rusage(); getrusage(RUSAGE_SELF, &after)
            func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
            let cpu = s(after.ru_utime) + s(after.ru_stime) - s(before.ru_utime) - s(before.ru_stime)
            c.lock.withLock {
                print("MEASURED video, \(label): \(c.bytes * 8 / 10_000) kbit/s, \(c.frames) frames sent, \(c.shown) shown, key frames \(c.keys) bytes, process \(Int(cpu * 10)) % of one core, skipped \(sender.skipped)")
                XCTAssertGreaterThan(c.frames, 95); XCTAssertEqual(c.shown, c.frames); XCTAssertEqual(c.profile, 66, "Baseline"); XCTAssertGreaterThanOrEqual(c.keys.count, 3); XCTAssertLessThan(c.bytes * 8 / 10, 90_000)
                XCTAssertEqual(c.last?.width, 240); XCTAssertEqual(c.last?.height, 320)
            }
        }
        receiving.cancel()
    }
    func testVideoAfterLoss() {
        func frame(_ first: UInt16, _ n: Int, key: Bool, whole: Bool = true) -> [StreamPacket] {
            (0..<n).map { i in
                var flags: StreamPacket.Flags = key ? .keyFrame : []
                if i < n - 1 || !whole { flags.insert(.more) }
                return StreamPacket(codec: .h264, flags: flags, stream: 1, sequence: first &+ UInt16(i),
                             data: i == 0 ? Data([0, 0, 0, 1, key ? 0x67 : 0x41, 1]) : Data([UInt8(i)]))
            }
        }
        func feed(_ p: [StreamPacket], _ a: inout FrameAssembler) -> [Int] { p.compactMap { a.add($0)?.count } }
        var a = FrameAssembler()
        XCTAssertEqual(feed(frame(0, 2, key: false), &a), []); XCTAssertTrue(a.needsKey, "cannot start in the middle")
        XCTAssertEqual(feed(frame(2, 3, key: true) + frame(5, 2, key: false), &a), [8, 7]); XCTAssertFalse(a.needsKey)
        var lossy = frame(7, 3, key: false); lossy.remove(at: 1)
        XCTAssertEqual(feed(lossy + frame(10, 2, key: false), &a), []); XCTAssertTrue(a.needsKey)
        XCTAssertEqual(feed(frame(12, 2, key: true), &a), [7])
        XCTAssertEqual(feed(frame(14, 2, key: true, whole: false) + frame(16, 2, key: true), &a), [7], "the sender gave up on a frame")
        XCTAssertEqual(feed(frame(16, 2, key: true), &a), [], "repeated")
        let decoder = VideoDecoder()
        XCTAssertFalse(decoder.decode(Data([0, 0, 1, 0x41, 1, 2, 3])) { _ in })
        for n in 1..<200 { _ = decoder.decode(AnnexB.start + [0x67] + Data((0..<n).map { _ in UInt8.random(in: 0...255) }) + AnnexB.start + [0x68, 0xce] + AnnexB.start + [0x65, 1, 2]) { _ in } }
    }
    func testVideoSlowsDown() {
        var full = false, sent: [StreamPacket] = []
        let s = VideoSender { if full { throw MeshError.full }; sent.append($0) }
        let t = Date(), frame = AnnexB.start + [0x67] + Data(count: 1000)
        s.add(frame, key: false, now: t); XCTAssertTrue(sent.isEmpty, "a key frame comes first")
        s.add(frame, key: true, now: t); XCTAssertEqual(sent.map(\.flags), [[.keyFrame, .more, .start], [.keyFrame, .more], [.keyFrame, .more], .keyFrame])
        full = true; s.add(frame, key: false, now: t + 1); XCTAssertTrue(s.busy); s.pump(now: t + 1.5); XCTAssertEqual(s.bitRate, 60_000)
        full = false; s.pump(now: t + 1.6); XCTAssertFalse(s.busy); XCTAssertEqual(s.bitRate, 40_000, "slow, but complete"); XCTAssertFalse(s.needsKey)
        full = true; s.add(frame, key: false, now: t + 2); s.pump(now: t + 3.1); XCTAssertFalse(s.busy); XCTAssertEqual(s.bitRate, 26_666); XCTAssertTrue(s.needsKey); XCTAssertEqual(s.skipped, 1)
        full = false; s.add(frame, key: false, now: t + 4); XCTAssertEqual(sent.count, 8); s.add(frame, key: true, now: t + 4); XCTAssertEqual(sent.map(\.sequence), Array(0..<12))
        for i in 0..<100 { s.add(frame, key: false, now: t + 10 + Double(i) * 3) }; XCTAssertEqual(s.bitRate, 120_000)
        // A request for a key frame changes nothing while one is on its way.
        full = true; s.add(frame, key: true, now: t + 900); s.keyRequested(now: t + 900.7); XCTAssertTrue(s.busy)
        full = false; s.pump(now: t + 900.8); XCTAssertFalse(s.busy); XCTAssertFalse(s.needsKey)
        full = true; for i in 0..<20 { s.add(frame, key: true, now: t + 1000 + Double(i) * 3); s.pump(now: t + 1002.6 + Double(i) * 3) }; XCTAssertEqual(s.bitRate, 24_000); XCTAssertTrue(s.needsKey)
    }
    func testVideoKeepsItsRateWhileEncryptionIsSetUp() {
        var ready = false, sent = 0
        let s = VideoSender { _ in if !ready { throw MeshError.noSession }; sent += 1 }
        let t = Date(), frame = AnnexB.start + [0x67] + Data(count: 1000)
        for i in 0..<20 { s.add(frame, key: true, now: t + Double(i) * 0.1) }
        XCTAssertEqual(sent, 0); XCTAssertTrue(s.needsKey); XCTAssertEqual(s.bitRate, 60_000)
        ready = true
        s.add(frame, key: true, now: t + 2.1)
        XCTAssertEqual(sent, 4); XCTAssertEqual(s.bitRate, 60_000)
    }
    /// The sender gives up a key frame half way, and the next one continues with the packet numbers that were left.
    /// The two must not be joined, whichever packet gets lost.
    func testKeyFrameAfterOneThatWasGivenUp() {
        for lost in -1..<8 {
            var room = 2, sent: [StreamPacket] = []
            let s = VideoSender { if room == 0 { throw MeshError.full }; room -= 1; sent.append($0) }
            let t = Date(), old = AnnexB.start + [0x67] + Data(repeating: 1, count: 1500), new = AnnexB.start + [0x67] + Data(repeating: 2, count: 1500)
            s.add(old, key: true, now: t); s.pump(now: t + 1.1)
            XCTAssertEqual(sent.map(\.sequence), [0, 1]); XCTAssertTrue(s.needsKey)
            room = 100
            s.add(new, key: true, now: t + 1.2)
            XCTAssertEqual(sent.map(\.sequence), Array(0..<7), "the numbers go on without a gap")
            var a = FrameAssembler()
            let frames = sent.enumerated().compactMap { $0.offset == lost ? nil : a.add($0.element) }
            XCTAssertEqual(frames, (2..<7).contains(lost) ? [] : [new], "lost packet \(lost)")
        }
    }
    /// The whole sender against a radio that takes 9 KB a second and has the queue of the core in front of it.
    /// (The encoder of the simulator makes larger key frames than the one in a phone, so there is less noise here.)
    func testVideoOverASlowRadio() async throws {
        final class Radio: @unchecked Sendable {
            let lock = NSLock(); var queued = 0.0, at = Date(), assembler = FrameAssembler(), frames: [Date] = [], refused = 0, bytes = 0
            func send(_ p: StreamPacket) throws {
                try lock.withLock {
                    let now = Date(); queued = max(0, queued - now.timeIntervalSince(at) * 9000); at = now
                    if p.codec == .h264 && queued > 2560 { refused += 1; throw MeshError.full }
                    queued += Double(p.data.count + 70); bytes += p.data.count
                    if p.codec == .h264, assembler.add(p) != nil { frames.append(now) }
                }
            }
        }
        for (label, draw) in [("test picture", { TestPicture.draw($0)! }), ("with camera noise", { self.noisy($0, 3) })] as [(String, (Int) -> CVPixelBuffer)] {
            let radio = Radio(), t = Transmission(video: true, send: radio.send), pictures = (0..<120).map(draw), t0 = Date()
            for (i, p) in pictures.enumerated() {
                for k in 0..<5 { t.add(Tone.samples(from: (i * 5 + k) * 320, count: 320)) }
                t.add(p)
                try await Task.sleep(for: .seconds(max(0, Double(i + 1) * 0.1 - Date().timeIntervalSince(t0))))
            }
            t.finish()
            try await Task.sleep(for: .seconds(0.3))
            let f = radio.lock.withLock { radio.frames }, gap = zip(f, f.dropFirst()).map { $1.timeIntervalSince($0) }.max() ?? 99
            print("MEASURED video at 9 KB/s, \(label): \(f.count) of 120 pictures in 12 s, longest pause \(Int(gap * 1000)) ms, \(radio.bytes * 8 / 12_000) kbit/s with voice, rate at the end \(t.bitRate / 1000) kbit/s")
            XCTAssertGreaterThan(f.count, 40)
            // The encoder of the simulator knows no low latency mode. Its key frames of a noisy picture have 10 KB, and next to
            // the voice these need 2.4 seconds. The encoder of a Mac stays below 0.5 seconds in the same test.
            XCTAssertLessThan(gap, 3)
        }
    }
    func testAnnexB() {
        XCTAssertEqual(AnnexB.units(Data([0, 0, 0, 1, 0x67, 1, 0, 0, 1, 0x68, 2, 0, 0, 0, 1, 0x65, 3, 0, 0, 3, 1])), [Data([0x67, 1]), Data([0x68, 2]), Data([0x65, 3, 0, 0, 3, 1])])
        XCTAssertEqual(AnnexB.units(Data()), []); XCTAssertEqual(AnnexB.units(Data([0, 0, 1])), []); XCTAssertEqual(AnnexB.units(Data([1, 2, 3])), [])
    }

    // MARK: Text and layout

    func testLiveTextIsCutBetweenCharacters() {
        XCTAssertEqual(Live.tail("hello"), Data("hello".utf8))
        let t = Live.tail(String(repeating: "👩‍🚒é", count: 60))
        XCTAssertLessThanOrEqual(t.count, 312); XCTAssertGreaterThan(t.count, 290); XCTAssertTrue(String(decoding: t, as: UTF8.self).hasSuffix("👩‍🚒é"))
        XCTAssertFalse(String(decoding: t, as: UTF8.self).contains("\u{fffd}"))
    }
    func testNobodyOverlapsInTheNetwork() {
        for (n, direct) in [(1, 1), (3, 1), (3, 3), (12, 4), (60, 6), (60, 12), (128, 12)] {
            let me = Identity().id, ids = (0..<n).map { _ in Identity().id }
            var hops: [PeerID: Int] = [:], links: Set<Web.Link> = []
            for (i, p) in ids.enumerated() {
                let q = i < direct ? me : ids[(i - direct) / 3]
                hops[p] = i < direct ? 0 : hops[q]! + 1
                if i % 7 != 6 { links.insert(.init(p, q)) } // of some nobody knows the neighbours
            }
            let l = WebLayout(Web(me: me, hops: hops, links: links), radius: 160), all = Array(l.place.values) + [.zero]
            XCTAssertEqual(l.place.count, n)
            var closest = CGFloat.infinity
            for i in all.indices { for j in 0..<i { closest = min(closest, hypot(all[i].x - all[j].x, all[i].y - all[j].y)) } }
            print("MEASURED network of \(n): circles of \(Int(l.size)) points, closest centres \(Int(closest))")
            XCTAssertTrue(all.allSatisfy { hypot($0.x, $0.y) < 165 })
            if n <= 60 { XCTAssertGreaterThanOrEqual(closest, l.size); XCTAssertGreaterThanOrEqual(l.size, 15) } // the web is another one each time
        }
    }
}
