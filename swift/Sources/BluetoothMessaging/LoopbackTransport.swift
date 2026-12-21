import Foundation

/// Connects messengers inside one process: for tests, previews and simulators, which have no Bluetooth.
public final class LoopbackTransport: LinkTransport {
    private final class End {
        weak var owner: LoopbackTransport?, far: End?
        var link = -1
        var ready = false
        var underway: [Data] = [], due = DispatchTime(uptimeNanoseconds: 0)
    }
    private weak var host: LinkHost?
    private var queue: DispatchQueue?
    private var ends: [End] = []
    private let mtu: Int, loss: Double, delay: ClosedRange<TimeInterval>

    /// What this side sends can be made as unreliable as a radio: `loss` is the share of frames that vanish,
    /// and `delay` how long each one takes. Frames of one link stay in order, as they do over Bluetooth.
    public init(mtu: Int = 185, loss: Double = 0, delay: ClosedRange<TimeInterval> = 0...0) {
        self.mtu = mtu; self.loss = loss; self.delay = delay
    }
    public func start(host: LinkHost, queue: DispatchQueue) {
        self.host = host
        self.queue = queue
        host.bluetooth(.on)
    }
    public func stop() {
        for e in ends { close(link: e.link) }
        host = nil
    }

    /// Join two started transports, as if their devices came into range.
    public static func connect(_ a: LoopbackTransport, _ b: LoopbackTransport) {
        let ea = End(), eb = End()
        ea.owner = a; eb.owner = b; ea.far = eb; eb.far = ea
        guard let qa = a.queue, let qb = b.queue else { return }
        guard qa.sync(execute: { a.attach(ea, initiator: true) }) else { return }
        let joined = qb.sync { b.attach(eb, initiator: false) }
        qa.sync {
            guard joined else { return a.end(ea) }
            guard ea.link >= 0 else { qb.async { b.end(eb) }; return }
            ea.ready = true
            a.flush(link: ea.link)
        }
    }
    private func attach(_ e: End, initiator: Bool) -> Bool {
        guard let link = host?.linkUp(initiator: initiator, mtu: mtu) else { return false }
        e.link = link
        e.ready = !initiator
        ends.append(e)
        return true
    }
    public func flush(link: Int) {
        guard let e = ends.first(where: { $0.link == link }), e.ready, let far = e.far, let o = far.owner else { return }
        while let f = host?.nextFrame(for: link) {
            if loss > 0 && Double.random(in: 0..<1) < loss { continue }
            if delay.upperBound == 0 {
                o.queue?.async { if far.link >= 0 { o.host?.received(f, on: far.link) } }
                continue
            }
            e.due = max(e.due, .now() + .random(in: delay))
            e.underway.append(f)
            queue?.asyncAfter(deadline: e.due) {
                let first = e.underway.removeFirst()
                o.queue?.async { if far.link >= 0 { o.host?.received(first, on: far.link) } }
            }
        }
    }
    public func close(link: Int) {
        guard let e = ends.first(where: { $0.link == link }) else { return }
        end(e)
        if let far = e.far, let o = far.owner { o.queue?.async { o.end(far) } }
    }
    private func end(_ e: End) {
        ends.removeAll { $0 === e }
        if e.link >= 0 { host?.linkDown(e.link) }
        e.link = -1
    }
    public func identified(link: Int, as peer: PeerID) {}
}
