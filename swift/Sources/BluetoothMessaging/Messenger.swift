import CBluetoothMessaging
import Foundation

/// Settings of a `Messenger`. The defaults suit phones and computers.
public struct MessengerOptions: Sendable {
    /// What this device tells the others about itself. Without `.relay` it passes nothing on.
    public var capabilities: Capabilities = [.relay, .media]
    /// Bytes. Larger incoming transfers produce an `.offer` event with `accepted == false` and wait for `accept`.
    public var autoAcceptLimit: UInt32 = 64 * 1024 * 1024
    /// A message fails after this many seconds without progress, for example because the person is out of range.
    public var transferTimeout: TimeInterval = 120
    /// Seconds between two announcements, with which the others notice that this device is still there.
    public var announceInterval: TimeInterval = 30
    /// The folder for received files. They are yours: nothing is ever deleted there after the `.message` event.
    public var downloads: URL = FileManager.default.temporaryDirectory.appendingPathComponent("btm", isDirectory: true)
    /// Store even small binary data messages before confirming delivery. Text stays in memory.
    public var storeDataAsFiles = false
    public init() {}
}

/// Sends messages, files and published data to nearby devices over a Bluetooth mesh.
///
///     let mesh = try Messenger(identity: .keychain(), name: "Ada")
///     mesh.start()
///     for await event in mesh.events { ... }
///
/// Create one when the app is launched and keep it. All methods can be called from any thread.
public final class Messenger: LinkHost, @unchecked Sendable {
    private enum Source { case data(Data), file(FileHandle, scoped: URL?) }
    private struct Key: Hashable { let peer: PeerID; let transfer: UInt32 }
    private struct Incoming { var offer: Offer; var data: Data?; var file: FileHandle?; var url: URL?; var got: UInt64 }

    /// Our own address, for example for a QR code.
    public let localID: PeerID
    /// Everything that happens, in order. Read it in one place only: two loops would each get a part of the events.
    /// Nothing is lost between creating the messenger and the first reading.
    public let events: AsyncStream<MeshEvent>
    private let out: AsyncStream<MeshEvent>.Continuation
    private let queue = DispatchQueue(label: "bluetooth-messaging")
    private let queueKey = DispatchSpecificKey<Bool>()
    private let node: OpaquePointer
    private let memory: UnsafeMutableRawPointer
    private let transport: LinkTransport
    private let options: MessengerOptions
    private var links = Set<Int>()
    private var sources: [UInt32: Source] = [:]
    private var incoming: [Key: Incoming] = [:]
    private var timer: DispatchSourceTimer?
    private var later: [() -> Void] = [] // what has to wait until the core has returned
    private var measuring = false
    private let time: () -> UInt64
    private static let linkCount = 12, peerCount = 512 // BTM_MAX_LINKS and BTM_MAX_PEERS of the non-embedded profile

    /// - Parameters:
    ///   - identity: who this device is, normally `.keychain()`. `Identity()` is a new one each time, for tests.
    ///   - name: what others see, at most 32 bytes of UTF-8. `rename` changes it.
    ///   - transport: Bluetooth, or a `LoopbackTransport` in tests and in the simulator.
    public convenience init(identity: Identity, name: String, options: MessengerOptions = .init(),
                            transport: LinkTransport = CoreBluetoothTransport()) throws {
        try self.init(identity: identity, name: name, options: options, transport: transport) { clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) }
    }
    /// `time`: nanoseconds that go on while the device sleeps. Tests bring their own.
    init(identity: Identity, name: String, options: MessengerOptions = .init(), transport: LinkTransport, time: @escaping () -> UInt64) throws {
        self.options = options
        self.transport = transport
        self.time = time
        localID = identity.id
        (events, out) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
        memory = .allocate(byteCount: btm_node_size(), alignment: 16)
        node = OpaquePointer(memory)
        queue.setSpecific(key: queueKey, value: true)

        var c = btm_config()
        c.host.user = Unmanaged.passUnretained(self).toOpaque()
        c.host.random = { _, buf, len in
            precondition(SecRandomCopyBytes(kSecRandomDefault, len, buf!) == errSecSuccess)
        }
        c.host.now = { Messenger.from($0).now() }
        c.host.on_event = { Messenger.from($0).handle($1!.pointee) }
        c.host.read = { Messenger.from($0).read($1, $2, $3!, Int($4)) }
        withUnsafeMutableBytes(of: &c.seed) { $0.copyBytes(from: identity.seed) }
        c.caps = options.capabilities.rawValue
        c.announce_ms = UInt32(options.announceInterval * 1000)
        c.timeout_ms = UInt32(options.transferTimeout * 1000)
        c.auto_accept = options.autoAcceptLimit
        c.unix_time = UInt32(Date().timeIntervalSince1970) // lets others tell our packets from recordings
        let r = name.withCString { s -> Int32 in c.name = s; return btm_init(node, &c) }
        btm_wipe_config(&c)
        try MeshError.check(r)
        try FileManager.default.createDirectory(at: options.downloads, withIntermediateDirectories: true)
    }

    deinit {
        timer?.cancel()
        btm_wipe(node)
        memory.deallocate()
        out.finish()
    }

    // MARK: Public API (callable from any thread)

    /// Switches Bluetooth on for this app and looks for others. The first time, the system asks the user for permission.
    public func start() { sync { transport.start(host: self, queue: queue); drive() } }
    /// Ends all connections. The identity stays the same, and `start` begins again.
    public func stop() {
        sync {
            transport.stop()
            for l in links { btm_link_down(node, Int32(l)) }
            links.removeAll()
            timer?.cancel()
            timer = nil
        }
    }
    /// Changes the name that others see.
    public func rename(_ name: String) { sync { btm_set_name(node, name); drive() } }

    /// Everybody who can be reached now, directly or through others.
    public var peers: [Peer] {
        sync {
            var buf = [btm_peer](repeating: btm_peer(), count: Self.peerCount)
            let n = Int(btm_peers(node, &buf, Int32(Self.peerCount)))
            return buf[..<n].map(peer)
        }
    }

    /// Who a peer, or with nil this device, is directly connected to. With `peers` it is the map of the network.
    public func neighbors(of peer: PeerID? = nil) -> [PeerID] {
        sync {
            var buf = [btm_id](repeating: btm_id(), count: 16)
            var raw = (peer ?? localID).raw
            let n = Int(btm_neighbors(node, &raw, &buf, 16))
            return buf[..<n].map { PeerID($0) }
        }
    }

    /// Send a message, encrypted end to end. Returns the transfer number that `.delivered`
    /// and `.failed` refer to. The peer may be out of range: sending starts when it appears, and fails after
    /// `timeout` seconds without progress (by default `transferTimeout`).
    ///
    /// Throws `MeshError.full` if 32 messages are under way.
    @discardableResult
    public func send(_ data: Data, kind: MessageKind = .data, mime: String = "", name: String = "", to peer: PeerID,
                     timeout: TimeInterval? = nil) throws -> UInt32 {
        try send(.data(data), size: UInt64(data.count), kind: kind, mime: mime, name: name, to: peer, timeout: timeout)
    }
    /// Send a text, encrypted end to end. It arrives as a `.message` event with `text`.
    @discardableResult
    public func send(text: String, to peer: PeerID, timeout: TimeInterval? = nil) throws -> UInt32 {
        try send(Data(text.utf8), kind: .text, mime: "text/plain", to: peer, timeout: timeout)
    }
    /// Send a file without loading it into memory. Do not change it before the transfer ends.
    @discardableResult
    public func send(file url: URL, kind: MessageKind = .file, mime: String = "application/octet-stream",
                     name: String? = nil, to peer: PeerID, timeout: TimeInterval? = nil) throws -> UInt32 {
        let scoped = url.startAccessingSecurityScopedResource()
        do {
            let h = try FileHandle(forReadingFrom: url)
            let size = try h.seekToEnd()
            return try send(.file(h, scoped: scoped ? url : nil), size: size, kind: kind, mime: mime,
                            name: name ?? url.lastPathComponent, to: peer, timeout: timeout)
        } catch {
            if scoped { url.stopAccessingSecurityScopedResource() }
            throw error
        }
    }
    /// Receive something that is larger than `autoAcceptLimit`.
    public func accept(_ offer: Offer) throws { try act(offer.from) { btm_accept(node, $0, offer.transfer) } }
    /// Refuse it. The sender gets `.failed` with the reason `.rejected`.
    public func reject(_ offer: Offer) throws {
        try act(offer.from) { btm_reject(node, $0, offer.transfer) }
        sync { discard(Key(peer: offer.from, transfer: offer.transfer)) }
    }
    /// Stop a message that is being sent (`outgoing`) or received. What has arrived so far is deleted.
    public func cancel(transfer: UInt32, with peer: PeerID, outgoing: Bool) throws {
        try act(peer) { btm_cancel(node, $0, transfer, outgoing ? 1 : 0) }
        sync { if outgoing { release(transfer) } else { discard(Key(peer: peer, transfer: transfer)) } }
    }
    /// One small encrypted packet that is not repeated if it gets lost: typing, a position, a value that changes all the time.
    /// At most 440 bytes. The first one to a peer throws `MeshError.noSession` and sets up encryption; send it again after `.secured`.
    /// With `bulk` it waits behind everything else and throws `MeshError.full` when the radio cannot keep up.
    public func datagram(_ data: Data, to peer: PeerID, bulk: Bool = false) throws {
        try act(peer) { btm_datagram(node, $0, [UInt8](data), data.count, bulk ? 1 : 0) }
    }

    /// Share our position or signal reading with a peer, encrypted. Repeat it every few seconds: single
    /// updates can get lost, and the first may only set up encryption.
    public func send(_ position: Position, to peer: PeerID) throws {
        do { try datagram(position.encoded, to: peer) } catch let e as MeshError where e.code == -5 {}
    }
    /// Measure the signal strength of direct peers and report it as `.signal` events.
    public var measuresSignal: Bool {
        get { sync { measuring } }
        set { sync { measuring = newValue; transport.measureSignal(newValue) } }
    }

    /// Publish up to 320 bytes to everyone in the mesh. It is signed; without a channel key
    /// anyone can read it. Nobody confirms that it was read; `Publication` says how many devices next to us have it.
    /// Throws `MeshError.full` if all connections are busy, but an urgent one waits instead.
    ///
    /// `urgent` is for calls for help: it overtakes everything else on its way. 240 bytes always fit. Three can go at once and
    /// then one every 20 seconds; more than that travel like any other.
    @discardableResult
    public func publish(_ data: Data, topic: String, channelKey: Data? = nil, urgent: Bool = false) throws -> Publication {
        precondition(channelKey == nil || channelKey!.count == 32, "a channel key has 32 bytes")
        return try sync {
            let k = channelKey.map { [UInt8]($0) }, dropped = droppedPackets
            let r = btm_publish_flags(node, topic, [UInt8](data), data.count, k, urgent ? Int32(BTM_URGENT) : 0)
            if r < 0 { try MeshError.check(r) }
            let p = Publication(number: btm_publication(node), passedTo: Int(r)), full = droppedPackets != dropped
            drive()
            if r == 0 && full && !urgent { throw MeshError.full }
            return p
        }
    }
    private var droppedPackets: UInt32 {
        var s = btm_stats()
        btm_get_stats(node, &s)
        return s.dropped_queue
    }
    /// Receive publications whose topic matches: `*` stands for one level, `**` for any number. At most 32 patterns.
    public func subscribe(_ pattern: String) throws { try sync { try MeshError.check(btm_subscribe(node, pattern)) } }
    /// Takes back `subscribe` with the same pattern.
    public func unsubscribe(_ pattern: String) throws { try sync { try MeshError.check(btm_unsubscribe(node, pattern)) } }
    /// Read publications that are encrypted with this key of 32 bytes. Subscribe to their topics as well. At most 16 keys.
    public func join(channelKey: Data) throws {
        precondition(channelKey.count == 32, "a channel key has 32 bytes")
        try sync { try MeshError.check(btm_add_channel(node, [UInt8](channelKey))) }
    }

    /// Counters since the messenger was created, for a status screen or for finding a fault.
    public struct Stats: Sendable {
        /// `forwarded`: packets passed on for others. `duplicates`: the same packet by a second way, which is normal.
        /// `dropped`: no room in a queue, or more than is passed on for one device. `invalid`: damaged or not genuine.
        /// `framesLost`: pieces that Bluetooth lost. `links`: connections right now.
        public var received, sent, forwarded, duplicates, dropped, invalid, framesLost, retransmits, handshakes, links: Int
    }
    /// The counters right now.
    public var stats: Stats {
        sync {
            var s = btm_stats()
            btm_get_stats(node, &s)
            return Stats(received: Int(s.rx_packets), sent: Int(s.tx_packets), forwarded: Int(s.forwarded),
                         duplicates: Int(s.duplicates), dropped: Int(s.dropped_queue), invalid: Int(s.dropped_invalid),
                         framesLost: Int(s.frames_lost), retransmits: Int(s.retransmits), handshakes: Int(s.handshakes),
                         links: links.count)
        }
    }

    // MARK: LinkHost (called on the queue by the transport)

    public func linkUp(initiator: Bool, mtu: Int) -> Int? {
        guard let l = (0..<Self.linkCount).first(where: { !links.contains($0) }),
              btm_link_up(node, Int32(l), initiator ? 1 : 0, Int32(mtu)) == 0 else { return nil }
        links.insert(l)
        queue.async { [weak self] in self?.drive() } // after the transport has stored the link number
        return l
    }
    public func linkDown(_ link: Int) {
        guard links.remove(link) != nil else { return }
        btm_link_down(node, Int32(link))
        drive()
    }
    public func received(_ frame: Data, on link: Int) {
        frame.withUnsafeBytes { btm_link_rx(node, Int32(link), $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
        drive()
    }
    public func nextFrame(for link: Int) -> Data? {
        var buf = [UInt8](repeating: 0, count: Int(BTM_FRAME_MAX))
        let n = btm_link_next(node, Int32(link), &buf)
        return n == 0 ? nil : Data(buf[..<n])
    }
    public func isWaiting(_ link: Int) -> Bool { btm_link_pending(node, Int32(link)) != 0 }
    public func isLinked(to peer: PeerID) -> Bool { links.contains { linkPeer($0) == peer } }
    public func isLinked(toPrefix p: String) -> Bool { links.contains { linkPeer($0)?.hex.hasPrefix(p) == true } }
    public func bluetooth(_ state: BluetoothState) { out.yield(.bluetooth(state)) }
    public func signal(_ rssi: Int, on link: Int) { if let p = linkPeer(link), rssi < 0 { out.yield(.signal(from: p, rssi: rssi)) } }

    // MARK: Engine

    private static func from(_ p: UnsafeMutableRawPointer?) -> Messenger {
        Unmanaged<Messenger>.fromOpaque(p!).takeUnretainedValue()
    }
    private func sync<T>(_ body: () throws -> T) rethrows -> T {
        DispatchQueue.getSpecific(key: queueKey) == true ? try body() : try queue.sync(execute: body)
    }
    private func act(_ peer: PeerID, _ f: (UnsafePointer<btm_id>) -> Int32) throws {
        try sync {
            var raw = peer.raw
            try MeshError.check(f(&raw))
            drive()
        }
    }
    private func send(_ source: Source, size: UInt64, kind: MessageKind, mime: String, name: String, to peer: PeerID,
                      timeout: TimeInterval?) throws -> UInt32 {
        try sync {
            var raw = peer.raw, x: UInt32 = 0
            let ms = UInt32(clamping: Int((timeout ?? 0) * 1000))
            try MeshError.check(btm_send(node, &raw, btm_kind(rawValue: UInt32(kind.rawValue)), mime, name, nil, size, ms, &x))
            sources[x] = source
            drive()
            return x
        }
    }
    private func linkPeer(_ l: Int) -> PeerID? {
        var raw = btm_id()
        return btm_link_peer(node, Int32(l), &raw) == 0 ? PeerID(raw) : nil
    }

    /// It goes on while iOS suspends the app. After a pause the core announces us at once, because the others are about to forget
    /// us, and gives everybody ten seconds to be heard again.
    private func now() -> UInt32 { UInt32(truncatingIfNeeded: time() / 1_000_000) }

    /// Run timers, deliver events and push out everything that is waiting.
    private func drive() {
        let wait = btm_tick(node)
        drain()
        for l in links where btm_link_pending(node, Int32(l)) != 0 { transport.flush(link: l) }
        drain()
        let t = timer ?? {
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.setEventHandler { [weak self] in self?.drive() }
            t.resume()
            timer = t
            return t
        }()
        t.schedule(deadline: .now() + .milliseconds(Int(wait)), leeway: .milliseconds(wait > 200 ? 50 : 2))
    }

    private func read(_ x: UInt32, _ off: UInt64, _ buf: UnsafeMutablePointer<UInt8>, _ len: Int) -> Int32 {
        switch sources[x] {
        case .data(let d):
            guard Int(off) + len <= d.count else { return -1 }
            d.copyBytes(to: buf, from: d.startIndex + Int(off)..<d.startIndex + Int(off) + len)
            return 0
        case .file(let h, _): return pread(h.fileDescriptor, buf, len, off_t(off)) == len ? 0 : -1
        case nil: return -1
        }
    }
    private func release(_ x: UInt32) {
        if case .file(let h, let scoped)? = sources.removeValue(forKey: x) {
            try? h.close()
            scoped?.stopAccessingSecurityScopedResource()
        }
    }
    private func discard(_ k: Key) {
        guard let i = incoming.removeValue(forKey: k) else { return }
        try? i.file?.close()
        if let u = i.url { try? FileManager.default.removeItem(at: u) }
    }

    private func drain() {
        while !later.isEmpty {
            let work = later
            later = []
            work.forEach { $0() }
        }
    }

    private func peer(_ p: btm_peer) -> Peer {
        var p = p
        let name = withUnsafeBytes(of: &p.name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let id = PeerID(p.id)
        return Peer(id: id, name: name, capabilities: .init(rawValue: p.caps), hops: Int(p.hops))
    }
    private func download(_ name: String) -> URL {
        // Keep only the extension of the sender's file name.
        let ext = (name as NSString).pathExtension.filter { $0.isLetter || $0.isNumber }.prefix(8)
        return options.downloads.appendingPathComponent(UUID().uuidString + (ext.isEmpty ? "" : "." + ext))
    }
    /// Runs inside the core, which confirms a message or a file to the sender once this has returned. So store first, and say so
    /// here if that fails. Nothing else may call the core from here.
    private func handle(_ r: btm_event) {
        let id = PeerID(r.peer), key = Key(peer: id, transfer: r.xfer), kind = MessageKind(rawValue: r.kind) ?? .data
        let inMemory = (kind == .text || (kind == .data && !options.storeDataAsFiles)) && r.size <= 4 << 20
        let e = (name: String(cString: r.name), mime: String(cString: r.mime), topic: String(cString: r.topic), data: r.data.map { Data(bytes: $0, count: Int(r.len)) } ?? Data())
        func refuse() { // most likely the disk is full
            var raw = r.peer
            btm_cancel(node, &raw, r.xfer, 0)
            discard(key)
            out.yield(.failed(peer: id, transfer: r.xfer, outgoing: false, reason: .unreadable))
        }
        switch r.type {
        case BTM_EV_PEER_UP, BTM_EV_PEER_UPDATE:
            let p = Peer(id: id, name: e.name, capabilities: .init(rawValue: r.caps), hops: Int(r.hops))
            out.yield(r.type == BTM_EV_PEER_UP ? .peerUp(p) : .peerUpdated(p))
        case BTM_EV_PEER_DOWN: out.yield(.peerDown(id))
        case BTM_EV_SESSION: out.yield(.secured(id))
        case BTM_EV_MESSAGE:
            let payload: Payload
            if inMemory {
                payload = .data(e.data)
            } else {
                let url = download(e.name)
                do { try e.data.write(to: url, options: .atomic) }
                catch { return refuse() }
                payload = .file(url)
            }
            out.yield(.message(ReceivedMessage(from: id, transfer: r.xfer, kind: kind, mime: e.mime, name: e.name,
                                               size: r.size, payload: payload)))
        case BTM_EV_OFFER:
            let o = Offer(from: id, transfer: r.xfer, kind: kind, mime: e.mime, name: e.name, size: r.size,
                          accepted: r.accepted != 0)
            var i = Incoming(offer: o, data: nil, file: nil, url: nil, got: 0)
            if inMemory {
                i.data = Data(count: Int(r.size))
            } else {
                let u = download(e.name)
                FileManager.default.createFile(atPath: u.path, contents: nil)
                i.file = try? FileHandle(forWritingTo: u)
                i.url = u
                if i.file == nil {
                    try? FileManager.default.removeItem(at: u)
                    var raw = r.peer
                    btm_reject(node, &raw, r.xfer)
                    return
                }
            }
            incoming[key] = i
            out.yield(.offer(o))
        case BTM_EV_CHUNK:
            guard incoming[key] != nil else { return }
            if let f = incoming[key]!.file {
                let ok = e.data.withUnsafeBytes { pwrite(f.fileDescriptor, $0.baseAddress, $0.count, off_t(r.offset)) == $0.count }
                if !ok { return refuse() }
            } else {
                incoming[key]!.data!.replaceSubrange(Int(r.offset)..<Int(r.offset) + e.data.count, with: e.data)
            }
            incoming[key]!.got += UInt64(e.data.count)
            out.yield(.receiving(from: id, transfer: r.xfer, bytes: incoming[key]!.got, size: r.size))
        case BTM_EV_RECEIVED:
            guard let i = incoming[key] else { return }
            guard (try? i.file?.close()) != nil || i.file == nil else { return refuse() }
            incoming[key] = nil
            out.yield(.message(ReceivedMessage(from: id, transfer: r.xfer, kind: kind, mime: e.mime, name: e.name, size: r.size,
                                               payload: i.url.map(Payload.file) ?? .data(i.data ?? Data()))))
        case BTM_EV_PROGRESS: out.yield(.sending(to: id, transfer: r.xfer, bytes: r.offset, size: r.size))
        case BTM_EV_DELIVERED:
            release(r.xfer)
            out.yield(.delivered(to: id, transfer: r.xfer))
        case BTM_EV_FAILED:
            if r.outgoing != 0 { release(r.xfer) } else { discard(key) }
            out.yield(.failed(peer: id, transfer: r.xfer, outgoing: r.outgoing != 0,
                              reason: TransferFailure(rawValue: r.reason) ?? .none))
        case BTM_EV_PUBLISH:
            out.yield(.published(from: id, name: e.name, topic: e.topic, data: e.data, encrypted: r.encrypted != 0))
        case BTM_EV_PASSED: out.yield(.passedOn(publication: r.xfer, neighbors: Int(r.offset), to: id))
        case BTM_EV_DATAGRAM:
            out.yield(Position(e.data).map { .position(from: id, $0) } ?? StreamPacket(e.data).map { .stream(from: id, $0) }
                      ?? .datagram(from: id, data: e.data))
        case BTM_EV_LINK_PEER: later.append { [transport] in transport.identified(link: Int(r.link), as: id) }
        case BTM_EV_LINK_CLOSE: later.append { [transport] in transport.close(link: Int(r.link)) }
        case BTM_EV_LINK_VERSION: out.yield(.otherVersion(newer: r.version > 2)) // we speak 2
        default: break
        }
    }
}

private func btm_wipe_config(_ c: inout btm_config) {
    withUnsafeMutableBytes(of: &c.seed) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
}
