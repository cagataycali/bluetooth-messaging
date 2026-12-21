package technology.tiny.bluetoothmessaging

import java.util.concurrent.ScheduledExecutorService

/**
 * Moves frames between devices. [BleTransport] does it over Bluetooth, [LoopbackTransport] inside one process; you can
 * write another one, for example for a cable. Every method is called on the messenger's thread, and implementations
 * must call the host on that thread too, by way of the executor given to [start].
 */
interface LinkTransport {
    /** Called again when something may have changed, for example after a permission was granted. */
    fun start(host: LinkHost, executor: ScheduledExecutorService)
    fun stop()
    /** Send as many frames as the link takes right now: call [LinkHost.nextFrame] until it is null. */
    fun flush(link: Int)
    /**
     * The mesh does not need this link, or it is dead. End the connection. If only the other side can do that, call
     * [LinkHost.linkDown], and [LinkHost.linkUp] again if frames still arrive ten seconds later.
     */
    fun close(link: Int)
    /** Now it is known who is at the other end of this link. */
    fun identified(link: Int, peer: PeerId)
    /** Report [LinkHost.signal] every couple of seconds for links where the platform allows it. */
    fun measureSignal(on: Boolean) {}
}

/** What a [LinkTransport] tells the messenger. */
interface LinkHost {
    val localId: PeerId
    /**
     * Register a new link. [mtu] is the largest frame we can send, or 0 if unknown. Returns null when no
     * more links are possible.
     */
    fun linkUp(initiator: Boolean, mtu: Int): Int?
    /** The connection has ended. The number may be given to another link. */
    fun linkDown(link: Int)
    /** A frame has arrived, exactly as the other side got it from [nextFrame]. */
    fun received(frame: ByteArray, link: Int)
    /** The next frame to send on this link, or null if nothing is waiting. */
    fun nextFrame(link: Int): ByteArray?
    /** Is there a link to this peer already? Saves a second connection to the same device. */
    fun isLinked(peer: PeerId): Boolean
    /** The same with the first digits of the ID, which is all that an advertisement has room for. */
    fun isLinked(prefix: String): Boolean
    fun bluetooth(state: BluetoothState)
    /** How well we hear the other end, in dBm. */
    fun signal(rssi: Int, link: Int)
}
