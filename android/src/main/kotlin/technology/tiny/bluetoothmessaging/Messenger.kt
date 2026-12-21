package technology.tiny.bluetoothmessaging

import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.receiveAsFlow
import java.io.Closeable
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.util.UUID
import java.util.concurrent.Callable
import java.util.concurrent.ExecutionException
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit

/** Settings of a [Messenger]. The usual values suit a phone. */
data class MessengerOptions(
    /** What this device offers to others. Without [Capabilities.Relay] it passes nothing on. */
    val capabilities: Capabilities = Capabilities.Relay + Capabilities.Media,
    /** Larger incoming transfers produce an [MeshEvent.Offered] event and wait for [Messenger.accept]. */
    val autoAcceptLimit: Int = 64 * 1024 * 1024,
    /** A transfer fails when nothing has been heard from the other side for this long. It is also the time a message waits for somebody who is away. */
    val transferTimeoutMs: Int = 120_000,
    /** How often this device tells the mesh that it is there. */
    val announceIntervalMs: Int = 30_000,
    /** Where received files are written. */
    val downloads: File = File(System.getProperty("java.io.tmpdir") ?: ".", "btm"),
    /** Store even small binary data messages before confirming delivery. Text stays in memory. */
    val storeDataAsFiles: Boolean = false,
)

/**
 * Sends messages, files and published data to nearby devices over a Bluetooth mesh.
 *
 *     val mesh = Messenger(Identity.keystore(context), "Ada", BleTransport(context))
 *     mesh.start()
 *     mesh.events.collect { ... }
 *
 * Keep one for the whole app, not one per screen. The functions can be called from any thread and return quickly; the
 * work happens on a thread of its own. What goes wrong at once is thrown as a [MeshException], what goes wrong later
 * arrives as [MeshEvent.Failed].
 *
 * @param name shown to everybody in the mesh, at most 32 bytes. Change it with [rename].
 * @param transport [BleTransport], or [LoopbackTransport] for tests.
 */
class Messenger(
    identity: Identity, name: String, private val transport: LinkTransport, private val options: MessengerOptions = MessengerOptions(),
) : LinkHost, Closeable {
    private sealed interface Source { class Bytes(val b: ByteArray) : Source; class Stored(val f: RandomAccessFile) : Source }
    private data class Key(val peer: PeerId, val transfer: Int)
    private class Incoming(val bytes: ByteArray?, val file: RandomAccessFile?, val path: File?) { var got = 0L }

    override val localId: PeerId = identity.id
    private val out = Channel<MeshEvent>(Channel.UNLIMITED)
    /** Everything that happens. Events wait until they are collected; collect from one place only. */
    val events: Flow<MeshEvent> = out.receiveAsFlow()

    @Volatile private var thread: Thread? = null
    private val executor = ScheduledThreadPoolExecutor(1) { r -> Thread(r, "bluetooth-messaging").also { it.isDaemon = true; thread = it } }
        .apply { removeOnCancelPolicy = true; executeExistingDelayedTasksAfterShutdownPolicy = false }

    // Everything below is only touched on that thread.
    private var node = 0L
    private val links = sortedSetOf<Int>()
    private val sources = HashMap<Int, Source>()
    private val incoming = HashMap<Key, Incoming>()
    private val later = ArrayDeque<() -> Unit>() // what has to wait until the core has returned
    private var timer: ScheduledFuture<*>? = null
    private var running = false
    private var measuring = false

    /**
     * Runs inside the core, which confirms a message or a file to the sender once [onEvent] has returned. So store
     * first, and refuse there what cannot be stored. Nothing else may call the core from here.
     */
    private val callbacks = object : Core.Callbacks {
        override fun onEvent(
            type: Int, peer: ByteArray, link: Int, transfer: Int, kind: Int, hops: Int, reason: Int, outgoing: Boolean,
            accepted: Boolean, encrypted: Boolean, urgent: Boolean, version: Int, caps: Int, size: Long, offset: Long,
            data: ByteArray, name: ByteArray, mime: ByteArray, topic: ByteArray,
        ) {
            val id = PeerId.of(peer)
            val key = Key(id, transfer)
            when (type) {
                PEER_UP -> emit(MeshEvent.PeerUp(Peer(id, name.decodeToString(), Capabilities(caps), hops)))
                PEER_UPDATE -> emit(MeshEvent.PeerUpdated(Peer(id, name.decodeToString(), Capabilities(caps), hops)))
                PEER_DOWN -> emit(MeshEvent.PeerDown(id))
                SESSION -> emit(MeshEvent.Secured(id))
                MESSAGE -> {
                    val payload = if (inMemory(MessageKind.of(kind), size)) Payload.Data(data) else {
                        val path = download(name.decodeToString())
                        try {
                            path.writeBytes(data)
                        } catch (_: IOException) {
                            path.delete()
                            return refuse(key)
                        }
                        Payload.Stored(path)
                    }
                    emit(message(key, kind, mime, name, size, payload))
                }
                OFFER -> offered(Offer(id, transfer, MessageKind.of(kind), mime.decodeToString(), name.decodeToString(), size, accepted))
                CHUNK -> chunk(key, offset, data, size)
                RECEIVED -> finished(key)?.let { emit(message(key, kind, mime, name, size, it)) }
                PROGRESS -> emit(MeshEvent.Sending(id, transfer, offset, size))
                DELIVERED -> { release(transfer); emit(MeshEvent.Delivered(id, transfer)) }
                FAILED -> {
                    if (outgoing) release(transfer) else discard(key)
                    emit(MeshEvent.Failed(id, transfer, outgoing, TransferFailure.entries.getOrElse(reason) { TransferFailure.NONE }))
                }
                PUBLISH -> emit(MeshEvent.Published(id, name.decodeToString(), topic.decodeToString(), data, encrypted, urgent))
                DATAGRAM -> emit(Position.decode(data)?.let { MeshEvent.Located(id, it) }
                    ?: StreamPacket.decode(data)?.let { MeshEvent.Stream(id, it) } ?: MeshEvent.Datagram(id, data))
                LINK_PEER -> later += { transport.identified(link, id) }
                LINK_CLOSE -> later += { transport.close(link) }
                PASSED -> emit(MeshEvent.PassedOn(transfer, offset.toInt(), id))
                LINK_VERSION -> emit(MeshEvent.OtherVersion(newer = version > 2)) // we speak 2
            }
        }
        override fun read(transfer: Int, offset: Long, length: Int): ByteArray? = when (val s = sources[transfer]) {
            is Source.Bytes -> if (offset + length <= s.b.size) s.b.copyOfRange(offset.toInt(), offset.toInt() + length) else null
            is Source.Stored -> ByteArray(length).takeIf { s.f.channel.readFully(it, offset) }
            null -> null
        }
    }

    init {
        options.downloads.mkdirs()
        sync {
            node = Core.create(callbacks, identity.seed, name.z(), options.capabilities.raw, options.announceIntervalMs,
                options.transferTimeoutMs, options.autoAcceptLimit)
        }
        check(node != 0L) { "could not create the node" }
    }

    // ---- Public API (callable from any thread) ----

    /** Begin to search and to be found. Also call it again after a Bluetooth permission was granted. */
    fun start() = sync { running = true; transport.start(this, executor); drive() }
    /** End all connections. [start] goes on with the same identity, and with transfers whose time is not over. */
    fun stop() = sync {
        running = false
        transport.stop()
        links.toList().forEach { linkDown(it) }
        timer?.cancel(false)
    }
    /** Erases the keys from memory. The messenger cannot be used afterwards. */
    override fun close() {
        stop()
        sync {
            Core.destroy(node)
            node = 0
            sources.keys.toList().forEach(::release)
            incoming.keys.toList().forEach(::discard)
        }
        executor.shutdown()
        out.close()
    }
    /** Change the name that others see. */
    fun rename(name: String) = sync { Core.setName(node, name.z()); drive() }

    /** Everybody in range right now, directly or through others. */
    val peers: List<Peer>
        get() {
            val b = sync { Core.peers(node) }
            return (b.indices step Core.PEER_BYTES).map { o ->
                val name = b.copyOfRange(o + 20, o + Core.PEER_BYTES).let { n -> n.copyOf(n.indexOf(0).let { if (it < 0) n.size else it }) }
                Peer(PeerId.of(b.copyOfRange(o, o + 16)), name.decodeToString(), Capabilities((b[o + 18].toInt() and 0xff) or (b[o + 19].toInt() and 0xff shl 8)), b[o + 16].toInt())
            }
        }

    /**
     * Who a peer, or with null this device, is directly connected to. With [peers] it is the map of the network.
     */
    fun neighbors(of: PeerId? = null): List<PeerId> =
        sync { Core.neighbors(node, of?.bytes) }.let { b -> (b.indices step 16).map { PeerId.of(b.copyOfRange(it, it + 16)) } }

    /**
     * Send a message, encrypted end to end. Returns the transfer number that [MeshEvent.Delivered] and
     * [MeshEvent.Failed] refer to. The peer may be out of range: sending starts when it appears.
     */
    fun send(
        data: ByteArray, to: PeerId, kind: MessageKind = MessageKind.DATA, mime: String = "", name: String = "", timeoutMs: Int = 0,
    ): Int = send(Source.Bytes(data.copyOf()), data.size.toLong(), kind, mime, name, to, timeoutMs)
    /** Send a text. It can have any length, but the other side keeps it in memory. */
    fun send(text: String, to: PeerId, timeoutMs: Int = 0): Int =
        send(text.encodeToByteArray(), to, MessageKind.TEXT, "text/plain", timeoutMs = timeoutMs)
    /** Send a file without loading it into memory. Do not change it before the transfer ends. */
    fun send(
        file: File, to: PeerId, kind: MessageKind = MessageKind.FILE, mime: String = "application/octet-stream",
        name: String = file.name, timeoutMs: Int = 0,
    ): Int {
        val f = RandomAccessFile(file, "r")
        try {
            return send(Source.Stored(f), f.length(), kind, mime, name, to, timeoutMs)
        } catch (e: MeshException) {
            f.close()
            throw e
        }
    }
    /** Let a transfer begin that is above [MessengerOptions.autoAcceptLimit]. */
    fun accept(offer: Offer) = act { Core.accept(node, offer.from.bytes, offer.transfer) }
    /** Refuse it. The sender gets [TransferFailure.REJECTED]. */
    fun reject(offer: Offer) {
        act { Core.reject(node, offer.from.bytes, offer.transfer) }
        sync { discard(Key(offer.from, offer.transfer)) }
    }
    /** Stop a transfer, ours or theirs. The other side gets [TransferFailure.CANCELLED]. */
    fun cancel(transfer: Int, peer: PeerId, outgoing: Boolean) {
        act { Core.cancel(node, peer.bytes, transfer, outgoing) }
        sync { if (outgoing) release(transfer) else discard(Key(peer, transfer)) }
    }
    /**
     * One small encrypted packet of up to 440 bytes that is not retransmitted: presence, typing, live sensor values. With
     * [bulk] it waits behind everything else and throws [MeshException.FULL] when the radio cannot keep up.
     */
    fun datagram(data: ByteArray, to: PeerId, bulk: Boolean = false) = act { Core.datagram(node, to.bytes, data, bulk) }

    /**
     * Share our position or signal reading with a peer, encrypted. Repeat it every few seconds: single
     * updates can get lost, and the first may only set up encryption.
     */
    fun send(position: Position, to: PeerId) {
        try {
            datagram(position.encode(), to)
        } catch (e: MeshException) {
            if (e.code != MeshException.NO_SESSION) throw e
        }
    }
    /** One packet of live voice, video or text. Use [bulk] for video, so that voice and messages go first. */
    fun send(packet: StreamPacket, to: PeerId, bulk: Boolean = packet.codec == Codec.H264) = datagram(packet.encode(), to, bulk)
    /** A stream packet for everyone in the mesh. Others find it in [MeshEvent.Published] and decode it. */
    fun publish(packet: StreamPacket, topic: String) = publish(packet.encode(), topic)

    /** Measure the signal strength of direct peers and report it as [MeshEvent.Signal]. */
    var measuresSignal: Boolean
        get() = sync { measuring }
        set(on) = sync { measuring = on; transport.measureSignal(on) }

    /**
     * Publish up to 320 bytes to everyone in the mesh. It is signed; without a channel key anyone can read it.
     * Nobody confirms that it was read. If nobody is near, it is lost: publish it again later, see [Publication].
     * Throws [MeshException.FULL] if all connections are busy.
     *
     * [urgent] is for calls for help: it overtakes everything else on its way. 240 bytes always fit. Three can go
     * at once and then one every 20 seconds; more than that travel like any other.
     */
    fun publish(data: ByteArray, topic: String, channelKey: ByteArray? = null, urgent: Boolean = false): Publication {
        checkKey(channelKey)
        return sync {
            val r = Core.publish(node, topic.z(), data, channelKey, urgent)
            if (r < 0) throw MeshException(r.toInt())
            drive()
            Publication(r.toInt(), (r shr 32).toInt())
        }
    }
    /** Receive publications whose topic matches: `*` stands for one level, `**` for any number. */
    fun subscribe(pattern: String) = sync { MeshException.check(Core.subscribe(node, pattern.z(), true)) }
    /** The same [pattern] as in [subscribe]. */
    fun unsubscribe(pattern: String) = sync { MeshException.check(Core.subscribe(node, pattern.z(), false)) }
    /** Read publications encrypted with this key of 32 bytes. Everybody who has it can read them, and write some. */
    fun join(channelKey: ByteArray) { checkKey(channelKey); sync { MeshException.check(Core.channel(node, channelKey, true)) } }
    /** Stop reading them. */
    fun leave(channelKey: ByteArray) { checkKey(channelKey); sync { MeshException.check(Core.channel(node, channelKey, false)) } }

    /** Counters since the start: packets, except for [links], the Bluetooth connections right now. [forwarded] were passed on for others. */
    data class Stats(
        val received: Long, val sent: Long, val forwarded: Long, val duplicates: Long, val dropped: Long, val invalid: Long,
        val framesLost: Long, val retransmits: Long, val handshakes: Long, val links: Int,
    )
    val stats: Stats get() = sync { Core.stats(node).let { Stats(it[0], it[1], it[2], it[3], it[4], it[5], it[6], it[7], it[8], links.size) } }

    // ---- LinkHost (called on our thread by the transport) ----

    override fun linkUp(initiator: Boolean, mtu: Int): Int? {
        val l = (0 until Core.MAX_LINKS).firstOrNull { it !in links } ?: return null
        if (Core.linkUp(node, l, initiator, mtu) != 0) return null
        links += l
        executor.execute(::drive) // after the transport has stored the link number
        return l
    }
    override fun linkDown(link: Int) {
        if (link !in links) return
        links -= link
        Core.linkDown(node, link)
        drive()
    }
    override fun received(frame: ByteArray, link: Int) {
        if (node == 0L) return
        Core.linkReceive(node, link, frame)
        drive()
    }
    override fun nextFrame(link: Int): ByteArray? = if (node == 0L) null else Core.linkNext(node, link)
    override fun isLinked(peer: PeerId) = links.any { linkPeer(it) == peer }
    override fun isLinked(prefix: String) = links.any { linkPeer(it)?.hex?.startsWith(prefix) == true }
    override fun bluetooth(state: BluetoothState) = emit(MeshEvent.Bluetooth(state))
    override fun signal(rssi: Int, link: Int) { if (rssi < 0) linkPeer(link)?.let { emit(MeshEvent.Signal(it, rssi)) } }

    // ---- Engine ----

    private fun <T> sync(body: () -> T): T {
        if (Thread.currentThread() === thread) return body()
        try {
            return executor.submit(Callable(body)).get()
        } catch (e: ExecutionException) {
            throw e.cause ?: e
        }
    }
    private fun act(f: () -> Int): Int = sync { f().also { MeshException.check(it); drive() } }
    private fun checkKey(k: ByteArray?) = require(k == null || k.size == 32) { "a channel key has 32 bytes" }

    private fun send(source: Source, size: Long, kind: MessageKind, mime: String, name: String, to: PeerId, timeoutMs: Int): Int = sync {
        val r = Core.send(node, to.bytes, kind.raw, mime.z(), name.z(), size, timeoutMs)
        if (r < 0) throw MeshException(r.toInt())
        sources[r.toInt()] = source
        drive()
        r.toInt()
    }
    private fun linkPeer(l: Int): PeerId? = Core.linkPeer(node, l)?.let(PeerId::of)
    private fun emit(e: MeshEvent) { out.trySend(e) }

    /** Run timers and push out everything that is waiting. */
    private fun drive() {
        if (node == 0L) return
        val wait = Core.tick(node)
        while (later.isNotEmpty()) later.removeFirst()()
        for (l in links.toList()) if (Core.linkPending(node, l)) transport.flush(l)
        timer?.cancel(false)
        if (running) timer = executor.schedule(::drive, wait.toLong(), TimeUnit.MILLISECONDS)
    }

    // ---- Received data (inside the core) ----

    private fun message(k: Key, kind: Int, mime: ByteArray, name: ByteArray, size: Long, payload: Payload) =
        MeshEvent.Message(ReceivedMessage(k.peer, k.transfer, MessageKind.of(kind), mime.decodeToString(), name.decodeToString(), size, payload))
    private fun release(transfer: Int) { (sources.remove(transfer) as? Source.Stored)?.f?.close() }
    private fun discard(k: Key) {
        val i = incoming.remove(k) ?: return
        i.file?.close()
        i.path?.delete()
    }
    private fun inMemory(kind: MessageKind, size: Long) =
        (kind == MessageKind.TEXT || (kind == MessageKind.DATA && !options.storeDataAsFiles)) && size <= 4 shl 20
    private fun download(name: String): File {
        val ext = name.substringAfterLast('.', "").filter { it.isLetterOrDigit() }.take(8)
        return File(options.downloads, UUID.randomUUID().toString() + if (ext.isEmpty()) "" else ".$ext")
    }
    private fun offered(o: Offer) {
        incoming[Key(o.from, o.transfer)] = if (inMemory(o.kind, o.size)) Incoming(ByteArray(o.size.toInt()), null, null) else {
            val path = download(o.name)
            try {
                Incoming(null, RandomAccessFile(path, "rw"), path)
            } catch (_: IOException) {
                Core.reject(node, o.from.bytes, o.transfer)
                return
            }
        }
        emit(MeshEvent.Offered(o))
    }
    private fun chunk(k: Key, offset: Long, data: ByteArray, size: Long) {
        val i = incoming[k] ?: return
        try {
            if (i.file != null) i.file.channel.writeFully(data, offset) else data.copyInto(i.bytes!!, offset.toInt())
        } catch (_: IOException) { return refuse(k) }
        i.got += data.size
        emit(MeshEvent.Receiving(k.peer, k.transfer, i.got, size))
    }
    private fun finished(k: Key): Payload? {
        val i = incoming[k] ?: return null
        try { i.file?.close() } catch (_: IOException) { refuse(k); return null }
        incoming -= k
        return if (i.path != null) Payload.Stored(i.path) else Payload.Data(i.bytes!!)
    }
    /** Most likely the storage is full. The sender learns that it did not arrive. */
    private fun refuse(k: Key) {
        Core.cancel(node, k.peer.bytes, k.transfer, false)
        discard(k)
        emit(MeshEvent.Failed(k.peer, k.transfer, false, TransferFailure.UNREADABLE))
    }

    private companion object {
        // btm_event_type
        const val PEER_UP = 1
        const val PEER_UPDATE = 2
        const val PEER_DOWN = 3
        const val SESSION = 4
        const val MESSAGE = 5
        const val OFFER = 6
        const val CHUNK = 7
        const val RECEIVED = 8
        const val PROGRESS = 9
        const val DELIVERED = 10
        const val FAILED = 11
        const val PUBLISH = 12
        const val DATAGRAM = 13
        const val LINK_PEER = 14
        const val LINK_CLOSE = 15
        const val LINK_VERSION = 16
        const val PASSED = 17

        /** Text for C. The glue adds the final zero. */
        fun String.z() = encodeToByteArray()
        fun java.nio.channels.FileChannel.readFully(into: ByteArray, at: Long): Boolean {
            val b = ByteBuffer.wrap(into)
            while (b.hasRemaining()) if (read(b, at + b.position()) <= 0) return false
            return true
        }
        fun java.nio.channels.FileChannel.writeFully(from: ByteArray, at: Long) {
            val b = ByteBuffer.wrap(from)
            while (b.hasRemaining()) write(b, at + b.position())
        }
    }
}
