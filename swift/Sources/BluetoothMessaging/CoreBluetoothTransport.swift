import CBluetoothMessaging
import CoreBluetooth
import Foundation
import os
#if os(iOS)
import UIKit
#endif

/// Scans, advertises, connects and accepts connections at the same time, so any two devices
/// running the library find each other without either one being "the server".
///
/// In the background iOS suspends the app, and no timer runs. A frame, a new or lost connection, or a search result wakes it for a
/// few seconds. A neighbour that is awake writes about every 30 seconds, which is enough to keep a phone in a pocket in the
/// mesh. If nobody writes, nothing wakes it: two suspended iPhones next to each other stay connected, but send no announcements, and
/// whoever knows them only through others forgets them after about 105 seconds, until something wakes them again.
public final class CoreBluetoothTransport: NSObject, LinkTransport {
    static let service = CBUUID(string: BTM_SERVICE_UUID)
    static let rx = CBUUID(string: BTM_RX_UUID)
    static let tx = CBUUID(string: BTM_TX_UUID)

    /// What went over one link, to see in the log where a transfer stopped.
    struct Traffic {
        var framesIn = 0, framesOut = 0, lastIn: Date?, lastOut: Date?, refused = 0, nudged = 0, reported = -1
        private var checked = 0, checks = 0
        mutating func came() { framesIn += 1; lastIn = Date() }
        mutating func went() { framesOut += 1; lastOut = Date() }
        /// Called every two seconds. True once frames have waited for ten seconds and not one was taken, apart from nudges. It counts
        /// calls and not the time, because after a pause in the background every link would look stuck.
        mutating func isStuck(waiting: Bool) -> Bool {
            let taken = framesOut - nudged
            checks = waiting && taken == checked ? checks + 1 : 0
            checked = taken
            return checks >= 5
        }
    }
    /// Sends over a connection that we opened, while Bluetooth says that it takes frames. If not, Bluetooth calls us when it does
    /// again, but that call can get lost: on a Mac one of 697 did, and the link was silent for two minutes. One frame written all
    /// the same brought it back within a second.
    final class Outlet {
        var traffic = Traffic()
        private let queue: DispatchQueue, patience: Double, isReady: () -> Bool, isWaiting: () -> Bool, next: () -> Data?, write: (Data) -> Void
        private var watching = false, stopped: DispatchTime? // since when frames wait and none goes out
        init(queue: DispatchQueue, patience: Double = 1.5, isReady: @escaping () -> Bool, isWaiting: @escaping () -> Bool,
             next: @escaping () -> Data?, write: @escaping (Data) -> Void) {
            (self.queue, self.patience, self.isReady, self.isWaiting, self.next, self.write) = (queue, patience, isReady, isWaiting, next, write)
        }
        func flush() {
            while isReady(), let f = next() { send(f) }
            if isReady() { return }
            traffic.refused += 1
            if !isWaiting() { return }
            let since = stopped ?? .now()
            stopped = since
            if watching { return }
            watching = true
            queue.asyncAfter(deadline: since + patience) { [weak self] in
                guard let self else { return }
                watching = false
                if let since = stopped, .now() >= since + patience, !isReady(), let f = next() {
                    traffic.nudged += 1
                    send(f)
                }
                flush()
            }
        }
        private func send(_ f: Data) {
            stopped = nil
            traffic.went()
            write(f)
        }
    }
    private final class Outbound {
        let peripheral: CBPeripheral
        var rx: CBCharacteristic?, tx: CBCharacteristic?, link: Int?, outlet: Outlet?
        var closed = false, known = false // known: it has proved who it is
        let started: Date
        init(_ p: CBPeripheral, started: Date = Date()) { peripheral = p; self.started = started }
    }
    private final class Inbound {
        let central: CBCentral
        let link: Int
        var known = false
        var held: Data? // a frame the Bluetooth stack could not take yet
        var traffic = Traffic()
        init(_ c: CBCentral, _ l: Int) { central = c; link = l }
    }

    private let restoreID: String?
    private weak var host: LinkHost?
    private var queue: DispatchQueue!
    private var central: CBCentralManager?
    private var server: CBPeripheralManager?
    private var txChar: CBMutableCharacteristic?
    private var outbound: [UUID: Outbound] = [:]
    private var inbound: [UUID: Inbound] = [:]
    private var peerOf: [UUID: PeerID] = [:]
    private var retryAfter: [UUID: Date] = [:], quietUntil: [UUID: Date] = [:]
    private var failures: [UUID: Int] = [:]
    private var housekeeping: DispatchSourceTimer?
    private var traffic = 0, phase = 0, scanning = false, measuring = false
    private var inBackground = false
    private static let maxOutbound = 6, patience = 20.0 // connections that we open, and seconds until one has to work
    private var ignoredWrites = 0, ignoredNotifications = 0, openedAgain = 0, ignoredReported = 0 // frames that belong to no link
    private var givenUp = 0 // links that took no frames any more
    private var aloneReported = ""
    private var observers: [NSObjectProtocol] = []
    #if os(iOS)
    private var app: UIApplication?, awake = UIBackgroundTaskIdentifier.invalid, awakeUntil = Date.distantPast
    #endif

    /// `restoreID` lets iOS relaunch the app in the background for Bluetooth activity.
    public init(restoreID: String? = nil) { self.restoreID = restoreID }

    public func start(host: LinkHost, queue: DispatchQueue) {
        self.host = host
        self.queue = queue
        if central != nil { return }
        var c: [String: Any] = [CBCentralManagerOptionShowPowerAlertKey: true], p: [String: Any] = [:]
        #if os(iOS)
        if let r = restoreID {
            c[CBCentralManagerOptionRestoreIdentifierKey] = r + ".central"
            p[CBPeripheralManagerOptionRestoreIdentifierKey] = r + ".peripheral"
        }
        #endif
        central = CBCentralManager(delegate: self, queue: queue, options: c)
        server = CBPeripheralManager(delegate: self, queue: queue, options: p)
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(200))
        t.setEventHandler { [weak self] in self?.tidy() }
        t.resume()
        housekeeping = t
        #if os(iOS)
        for (name, value) in [(UIApplication.didEnterBackgroundNotification, true), (UIApplication.willEnterForegroundNotification, false)] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                queue.async { self?.background(value) }
            })
        }
        // iOS may have started the app in the background, and then there is no notification.
        DispatchQueue.main.async { [weak self] in
            let app = UIApplication.shared, b = app.applicationState == .background
            queue.async {
                self?.app = app
                self?.background(b)
            }
        }
        #endif
    }

    public func stop() {
        housekeeping?.cancel()
        housekeeping = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        central?.stopScan()
        for o in outbound.values { central?.cancelPeripheralConnection(o.peripheral) }
        server?.stopAdvertising()
        server?.removeAllServices()
        central = nil
        server = nil
        outbound.removeAll()
        inbound.removeAll()
    }

    public func flush(link: Int) {
        if let o = outbound.values.first(where: { $0.link == link }) { o.outlet?.flush() } else if let i = inbound.values.first(where: { $0.link == link }), let server, let txChar {
            while let f = i.held ?? host?.nextFrame(for: link) {
                i.held = nil
                traffic += 1
                if !server.updateValue(f, for: txChar, onSubscribedCentrals: [i.central]) {
                    i.held = f
                    i.traffic.refused += 1
                    break
                }
                i.traffic.went()
            }
        }
    }

    public func close(link: Int) {
        // Only the side that opened a connection can end it, so forget one that was opened to us. Its next write after a while
        // opens the link again.
        if let i = inbound.first(where: { $0.value.link == link }) {
            inbound[i.key] = nil
            quietUntil[i.key] = Date().addingTimeInterval(10)
            host?.linkDown(link)
            return
        }
        guard let o = outbound.values.first(where: { $0.link == link }) else { return }
        o.closed = true
        central?.cancelPeripheralConnection(o.peripheral)
    }

    public func identified(link: Int, as peer: PeerID) {
        inbound.values.first { $0.link == link }?.known = true
        if let o = outbound.values.first(where: { $0.link == link }) {
            o.known = true
            peerOf[o.peripheral.identifier] = peer
            failures[o.peripheral.identifier] = nil
        }
    }

    public func measureSignal(_ on: Bool) { measuring = on }

    // MARK: -

    private func background(_ on: Bool) {
        inBackground = on
        if on {
            scan(true)
            stayAwake()
        }
    }

    /// Something woke us. Not every answer is ready at once (acknowledgements wait a moment, and so does a radio that is full), so
    /// ask iOS for a few more seconds before it suspends us again.
    private func stayAwake() {
        #if os(iOS)
        guard inBackground, let app else { return }
        awakeUntil = Date().addingTimeInterval(4)
        guard awake == .invalid else { return }
        // iOS calls this on the main thread when it wants us to stop earlier, and we must have stopped when it returns.
        awake = app.beginBackgroundTask(withName: "Bluetooth") { [queue] in queue!.sync { self.sleep() } }
        if awake != .invalid { sleepWhenQuiet() }
        #endif
    }
    #if os(iOS)
    private func sleepWhenQuiet() {
        let left = awakeUntil.timeIntervalSinceNow
        if left <= 0 { return sleep() }
        queue.asyncAfter(deadline: .now() + left) { [weak self] in self?.sleepWhenQuiet() }
    }
    private func sleep() {
        guard awake != .invalid else { return }
        app?.endBackgroundTask(awake)
        awake = .invalid
    }
    #endif

    /// Whether to search now. Searching shares the radio with our connections, so it pauses during transfers and
    /// runs a quarter of the time once we are connected to someone we can talk to. In the background it never pauses: our timer
    /// stops when iOS suspends the app, and only a search that is still on wakes us when somebody comes.
    static func shouldScan(inBackground: Bool, busy: Bool, linked: Bool, phase: Int) -> Bool {
        inBackground || !(busy || (linked && phase >= 2))
    }

    private func scan(_ on: Bool) {
        guard let central, central.state == .poweredOn else { return }
        if scanning || !on { central.stopScan() }
        scanning = on
        if !on { return }
        // Restarting makes CoreBluetooth report devices again that it has already reported once.
        central.scanForPeripherals(withServices: [Self.service])
        for p in central.retrieveConnectedPeripherals(withServices: [Self.service]) { consider(p, name: nil) }
    }

    /// Try a device again that we have just lost. In the background we cannot wait first, because iOS suspends us, and it reports
    /// each device only once in a search. But it keeps an attempt to connect for as long as it takes, and wakes us when the
    /// device is back. Not for ever with a device that takes connections but has nothing for us: that costs both of us battery.
    private func tryAgain(_ id: UUID) {
        guard inBackground, failures[id] ?? 0 < 5, let central, central.state == .poweredOn else { return }
        if let p = central.retrievePeripherals(withIdentifiers: [id]).first { consider(p, name: nil) }
    }

    private func tidy() {
        for o in outbound.values where o.link == nil && Date().timeIntervalSince(o.started) > Self.patience && !isAwaited(o) {
            central?.cancelPeripheralConnection(o.peripheral)
            drop(o.peripheral.identifier, failed: true)
        }
        let busy = traffic > 20, linked = inbound.values.contains(where: \.known) || outbound.values.contains(where: \.known)
        traffic = 0
        if measuring { for o in outbound.values where o.link != nil { o.peripheral.readRSSI() } }
        phase = (phase + 1) % 8
        if !Self.shouldScan(inBackground: inBackground, busy: busy, linked: linked, phase: phase) { if scanning { scan(false) } }
        else if !scanning || (phase % 3 == 0 && !busy) { scan(true) }
        advertise()
        // iOS tells us when a link takes frames again. Should that call get lost, the link would stay silent for ever.
        for l in outbound.values.compactMap(\.link) + inbound.values.map(\.link) { flush(link: l) }
        giveUpStuckLinks()
        report()
    }

    /// Whether a link takes frames is only known from Bluetooth, and it has been seen to say no for minutes while the connection
    /// was fine. A new connection helps.
    private func giveUpStuckLinks() {
        for (id, o) in outbound {
            guard let l = o.link, o.outlet?.traffic.isStuck(waiting: host?.isWaiting(l) == true) == true else { continue }
            givenUp += 1
            central?.cancelPeripheralConnection(o.peripheral)
            drop(id, failed: true) // connects again after a few seconds
        }
        for (id, i) in inbound where i.traffic.isStuck(waiting: i.held != nil || host?.isWaiting(i.link) == true) {
            givenUp += 1
            inbound[id] = nil // only the other side can end the connection; its next write opens the link again
            host?.linkDown(i.link)
        }
    }

    /// One line per link with new traffic or something waiting. In debug builds, and with the compilation condition LINK_LOG.
    private func report() {
        #if DEBUG || LINK_LOG
        func line(_ link: Int, _ role: String, _ t: inout Traffic, held: Bool, ready: Bool) {
            let waiting = host?.isWaiting(link) == true, sum = t.framesIn + t.framesOut
            if sum == t.reported && !waiting && !held { return }
            t.reported = sum
            func ago(_ d: Date?) -> String { d.map { String(format: "%.1f s ago", -$0.timeIntervalSinceNow) } ?? "never" }
            let state = (waiting ? "frames waiting" : "nothing waiting") + (held ? ", one frame held" : "") + (ready ? "" : ", radio full") + (inBackground ? ", in background" : "")
            let text = "link \(link) as \(role): in \(t.framesIn), last \(ago(t.lastIn)); out \(t.framesOut), last \(ago(t.lastOut)), nudged \(t.nudged); refused \(t.refused); \(state); links given up \(givenUp)"
            Self.log.notice("\(text, privacy: .public)") // numbers only, nothing about people
        }
        for o in outbound.values { if let l = o.link, let out = o.outlet { line(l, "central", &out.traffic, held: false, ready: o.peripheral.canSendWriteWithoutResponse) } }
        for i in inbound.values { line(i.link, "peripheral", &i.traffic, held: i.held != nil, ready: i.held == nil) }
        if inbound.isEmpty && !outbound.values.contains(where: { $0.link != nil }) {
            let alone = "no links: searching \(central?.isScanning == true), waiting for \(outbound.count) devices" + (inBackground ? ", in background" : "")
            if alone != aloneReported { Self.log.notice("\(alone, privacy: .public)") }
            aloneReported = alone
        } else { aloneReported = "" }
        if ignoredWrites + ignoredNotifications + givenUp != ignoredReported {
            ignoredReported = ignoredWrites + ignoredNotifications + givenUp
            Self.log.notice("without a link: \(self.ignoredWrites) writes, \(self.ignoredNotifications) notifications; links opened again \(self.openedAgain), given up \(self.givenUp)")
        }
        #endif
    }
    private static let log = Logger(subsystem: "bluetooth-messaging", category: "links")

    private func consider(_ p: CBPeripheral, name: String?) {
        let id = p.identifier
        guard let host, outbound[id] == nil else { return }
        let wait = max(0, retryAfter[id]?.timeIntervalSinceNow ?? 0)
        if wait > 0 && !inBackground { return } // the next search finds it again
        if let known = peerOf[id], host.isLinked(to: known) { return }
        // Advertised name = first digits of the peer ID. Only a hint to avoid double connections.
        if let name, name.count == 8, name == host.localID.short || host.isLinked(toPrefix: name) { return }
        if outbound.count >= Self.maxOutbound {
            // Who is here goes before who may come back some day.
            guard let old = outbound.values.filter({ isAwaited($0) && -$0.started.timeIntervalSinceNow > Self.patience }).min(by: { $0.started < $1.started }) else { return }
            outbound[old.peripheral.identifier] = nil
            central?.cancelPeripheralConnection(old.peripheral)
        }
        outbound[id] = Outbound(p, started: Date().addingTimeInterval(wait))
        p.delegate = self
        if p.state == .connected && wait == 0 { p.discoverServices([Self.service]) }
        else { central?.connect(p, options: wait > 0 ? [CBConnectPeripheralOptionStartDelayKey: wait] : nil) }
    }
    /// In the background an attempt may take as long as it likes.
    private func isAwaited(_ o: Outbound) -> Bool { inBackground && o.link == nil && o.peripheral.state == .connecting }

    private func drop(_ id: UUID, failed: Bool) {
        guard let o = outbound.removeValue(forKey: id) else { return }
        if let l = o.link { host?.linkDown(l) }
        if failed {
            let n = (failures[id] ?? 0) + 1
            failures[id] = n
            retryAfter[id] = Date().addingTimeInterval(min(60, pow(2, Double(n))))
        } else {
            // The mesh wanted it closed. If there is another link to the same peer, both may have shared one radio
            // connection, so let the peer reconnect first. If it never said who it is, there is no hurry either.
            let dead = peerOf[id].map { host?.isLinked(to: $0) == false } ?? false
            retryAfter[id] = Date().addingTimeInterval(o.closed && !dead ? 30 : 1)
        }
        tryAgain(id)
    }

    private func advertise() {
        guard let server, server.state == .poweredOn, txChar != nil, !server.isAdvertising, let host else { return }
        server.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [Self.service],
                                 CBAdvertisementDataLocalNameKey: host.localID.short])
    }

    private func report(_ s: CBManagerState) {
        switch s {
        case .poweredOn: host?.bluetooth(.on)
        case .poweredOff: host?.bluetooth(.off)
        case .unauthorized: host?.bluetooth(.unauthorized)
        case .unsupported: host?.bluetooth(.unsupported)
        default: host?.bluetooth(.starting)
        }
    }
}

extension CoreBluetoothTransport: CBCentralManagerDelegate, CBPeripheralDelegate {
    public func centralManagerDidUpdateState(_ c: CBCentralManager) {
        report(c.state)
        if c.state == .poweredOn {
            for o in outbound.values where o.link == nil { // restored by iOS
                if o.peripheral.state == .connected { o.peripheral.discoverServices([Self.service]) } else { c.connect(o.peripheral) }
            }
            scan(true)
        } else {
            scanning = false
            for id in Array(outbound.keys) { drop(id, failed: false) }
        }
    }
    public func centralManager(_ c: CBCentralManager, willRestoreState dict: [String: Any]) {
        #if os(iOS)
        for p in dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? [] {
            p.delegate = self
            outbound[p.identifier] = Outbound(p)
        }
        #endif
    }
    public func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData a: [String: Any], rssi: NSNumber) {
        consider(p, name: a[CBAdvertisementDataLocalNameKey] as? String)
    }
    public func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        stayAwake()
        p.discoverServices([Self.service])
    }
    public func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        drop(p.identifier, failed: true)
    }
    public func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        stayAwake()
        drop(p.identifier, failed: outbound[p.identifier]?.link == nil)
        scan(true)
    }
    public func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = p.services?.first(where: { $0.uuid == Self.service }) else {
            central?.cancelPeripheralConnection(p)
            return
        }
        p.discoverCharacteristics([Self.rx, Self.tx], for: s)
    }
    public func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        guard let o = outbound[p.identifier], let rx = s.characteristics?.first(where: { $0.uuid == Self.rx }),
              let tx = s.characteristics?.first(where: { $0.uuid == Self.tx }) else {
            central?.cancelPeripheralConnection(p)
            return
        }
        o.rx = rx
        o.tx = tx
        p.setNotifyValue(true, for: tx)
    }
    public func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard let o = outbound[p.identifier], o.link == nil, c.isNotifying else { return }
        guard let rx = o.rx, let l = host?.linkUp(initiator: true, mtu: p.maximumWriteValueLength(for: .withoutResponse)) else {
            central?.cancelPeripheralConnection(p)
            return
        }
        o.link = l
        o.outlet = Outlet(queue: queue, isReady: { p.state == .connected && p.canSendWriteWithoutResponse },
                          isWaiting: { [weak self] in self?.host?.isWaiting(l) == true }, next: { [weak self] in self?.host?.nextFrame(for: l) },
                          write: { [weak self] f in
                              self?.traffic += 1
                              p.writeValue(f, for: rx, type: .withoutResponse)
                          })
    }
    public func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        stayAwake()
        traffic += 1
        guard let v = c.value else { return }
        guard let o = outbound[p.identifier], let l = o.link else { ignoredNotifications += 1; return }
        o.outlet?.traffic.came()
        host?.received(v, on: l)
    }
    public func peripheral(_ p: CBPeripheral, didReadRSSI rssi: NSNumber, error: Error?) {
        if let l = outbound[p.identifier]?.link, error == nil { host?.signal(rssi.intValue, on: l) }
    }
    public func peripheralIsReady(toSendWriteWithoutResponse p: CBPeripheral) {
        if let l = outbound[p.identifier]?.link { flush(link: l) }
    }
    public func peripheral(_ p: CBPeripheral, didModifyServices invalidated: [CBService]) {
        // The other app restarted: its service is new even if the connection survived.
        if invalidated.contains(where: { $0.uuid == Self.service }) { central?.cancelPeripheralConnection(p) }
    }
}

extension CoreBluetoothTransport: CBPeripheralManagerDelegate {
    public func peripheralManagerDidUpdateState(_ s: CBPeripheralManager) {
        guard s.state == .poweredOn else {
            for i in inbound.values { host?.linkDown(i.link) }
            inbound.removeAll()
            txChar = nil
            return
        }
        if txChar != nil { advertise(); return }
        s.removeAllServices()
        let rx = CBMutableCharacteristic(type: Self.rx, properties: [.write, .writeWithoutResponse], value: nil, permissions: .writeable)
        let tx = CBMutableCharacteristic(type: Self.tx, properties: .notify, value: nil, permissions: .readable)
        let svc = CBMutableService(type: Self.service, primary: true)
        svc.characteristics = [rx, tx]
        txChar = tx
        s.add(svc)
    }
    public func peripheralManager(_ s: CBPeripheralManager, willRestoreState dict: [String: Any]) {
        #if os(iOS)
        let services = dict[CBPeripheralManagerRestoredStateServicesKey] as? [CBMutableService] ?? []
        guard let tx = services.first(where: { $0.uuid == Self.service })?.characteristics?
            .first(where: { $0.uuid == Self.tx }) as? CBMutableCharacteristic else { return }
        txChar = tx
        for c in tx.subscribedCentrals ?? [] { subscribe(c) }
        #endif
    }
    public func peripheralManager(_ s: CBPeripheralManager, didAdd service: CBService, error: Error?) { advertise() }

    private func subscribe(_ c: CBCentral) {
        stayAwake()
        quietUntil[c.identifier] = nil
        if let old = inbound.removeValue(forKey: c.identifier) { host?.linkDown(old.link) }
        if let l = host?.linkUp(initiator: false, mtu: c.maximumUpdateValueLength) { inbound[c.identifier] = Inbound(c, l) }
    }
    public func peripheralManager(_ s: CBPeripheralManager, central c: CBCentral, didSubscribeTo ch: CBCharacteristic) { subscribe(c) }
    public func peripheralManager(_ s: CBPeripheralManager, central c: CBCentral, didUnsubscribeFrom ch: CBCharacteristic) {
        stayAwake()
        if let i = inbound.removeValue(forKey: c.identifier) { host?.linkDown(i.link) }
        scan(true)
        tryAgain(c.identifier)
    }
    public func peripheralManager(_ s: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        stayAwake()
        traffic += requests.count
        for r in requests {
            guard let v = r.value else { continue }
            let id = r.central.identifier
            if inbound[id] == nil {
                // We lost the link, for example because iOS reported the end of the old connection after the start of the
                // new one, and the other side does not know. It would go on sending to us in vain for ever.
                ignoredWrites += 1
                if quietUntil[id] ?? .distantPast < Date(), let c = txChar?.subscribedCentrals?.first(where: { $0.identifier == id }) { openedAgain += 1; subscribe(c) }
            }
            if let i = inbound[id] { i.traffic.came(); host?.received(v, on: i.link) }
        }
        if let first = requests.first { s.respond(to: first, withResult: .success) }
    }
    public func peripheralManagerIsReady(toUpdateSubscribers s: CBPeripheralManager) {
        // All links share one queue in the radio. Who has waited longest goes first, or a large transfer would keep the others silent.
        for i in inbound.values.sorted(by: { ($0.traffic.lastOut ?? .distantPast) < ($1.traffic.lastOut ?? .distantPast) }) { flush(link: i.link) }
    }
}
