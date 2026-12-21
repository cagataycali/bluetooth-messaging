import Foundation

/// Moves frames between devices. You only need this to bring your own radio: `CoreBluetoothTransport` and
/// `LoopbackTransport` are included. Every method is called on the messenger's queue, and
/// implementations must call the host on that queue too.
public protocol LinkTransport: AnyObject {
    /// Look for devices and let them find us. Keep only a weak reference to the host.
    func start(host: LinkHost, queue: DispatchQueue)
    /// End all connections. `start` can follow.
    func stop()
    /// Send as many frames as the link takes right now: call `host.nextFrame` until it is nil.
    func flush(link: Int)
    /// The mesh does not need this link, or it is dead. End the connection. If only the other side can do that, call
    /// `host.linkDown`, and `host.linkUp` again if frames still arrive ten seconds later.
    func close(link: Int)
    /// Who is at the other end. Use it to avoid a second connection to the same device.
    func identified(link: Int, as peer: PeerID)
    /// Report `host.signal` every couple of seconds for links where the platform allows it.
    func measureSignal(_ on: Bool)
}

/// The side of a `Messenger` that a `LinkTransport` talks to.
public protocol LinkHost: AnyObject {
    var localID: PeerID { get }
    /// Register a new link. `mtu` is the largest frame we can send, or 0 if unknown.
    /// Returns nil when no more links are possible.
    func linkUp(initiator: Bool, mtu: Int) -> Int?
    /// The connection has ended. Its number can be used again afterwards.
    func linkDown(_ link: Int)
    /// One frame, exactly as the other side sent it.
    func received(_ frame: Data, on link: Int)
    /// The next frame to send, or nil. Send every frame that you take, in this order.
    func nextFrame(for link: Int) -> Data?
    /// Whether `nextFrame` would return something.
    func isWaiting(_ link: Int) -> Bool
    func isLinked(to peer: PeerID) -> Bool
    /// The same for the first digits of an ID, which a device advertises as its Bluetooth name.
    func isLinked(toPrefix prefix: String) -> Bool
    /// Report a change, for the `.bluetooth` event.
    func bluetooth(_ state: BluetoothState)
    /// Signal strength in dBm.
    func signal(_ rssi: Int, on link: Int)
}

public extension LinkTransport {
    func measureSignal(_ on: Bool) {}
}
