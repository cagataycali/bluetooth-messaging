package technology.tiny.bluetoothmessaging

import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.mapNotNull
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.ScheduledExecutorService
import kotlin.random.Random

class MessengerTest {
    private class Node(val m: Messenger, val t: LoopbackTransport)
    private val open = mutableListOf<Messenger>()

    private fun node(name: String, options: MessengerOptions = MessengerOptions()): Node {
        val t = LoopbackTransport()
        val m = Messenger(Identity.random(), name, t, options)
        open += m
        m.start()
        return Node(m, t)
    }
    private fun join(a: Node, b: Node) = LoopbackTransport.connect(a.t, b.t)
    /** The first event [pick] accepts. Earlier events are gone afterwards. */
    private fun <T : Any> Node.wait(pick: (MeshEvent) -> T?): T = runBlocking { withTimeout(20_000) { m.events.mapNotNull { pick(it) }.first() } }
    private fun Node.message() = wait { (it as? MeshEvent.Message)?.message }
    private fun Node.peer() = wait { (it as? MeshEvent.PeerUp)?.peer }
    /** A neighbour counts once it has proven who it is. That may be a moment after PeerUp, and then PassedOn brings the number. */
    private fun Node.reaches(n: Int, p: Publication) {
        if (p.passedTo != n) wait { e -> e.takeIf { it is MeshEvent.PassedOn && it.publication == p.number && it.neighbors == n } }
    }

    @After fun closeAll() = open.forEach { it.close() }

    @Test fun textAcrossARelay() {
        val (a, r, b) = listOf("a", "relay", "b").map { node(it) }
        join(a, r); join(r, b)
        val x = a.m.send("héllo 👋", b.m.localId)
        val got = b.message()
        assertEquals("héllo 👋", got.text)
        assertEquals(a.m.localId, got.from)
        assertEquals(x, got.transfer)
        assertEquals(MeshEvent.Delivered(b.m.localId, x), a.wait { it as? MeshEvent.Delivered })
        assertEquals(1, a.m.peers.first { it.id == b.m.localId }.hops)
        assertTrue(r.m.stats.forwarded > 0)
    }

    @Test fun mapOfTheNetwork() {
        val (a, r, b) = listOf("Ada", "relay 🚲", "b").map { node(it, MessengerOptions(announceIntervalMs = 300)) }
        join(a, r); join(r, b)
        val ids = { n: List<PeerId> -> n.map { it.hex }.toSet() }
        val until = System.currentTimeMillis() + 10_000
        while (ids(a.m.neighbors(r.m.localId)).size < 2 && System.currentTimeMillis() < until) Thread.sleep(50)
        assertEquals(ids(listOf(r.m.localId)), ids(a.m.neighbors()))
        assertEquals(ids(listOf(a.m.localId, b.m.localId)), ids(a.m.neighbors(r.m.localId)))
        assertEquals("relay 🚲", a.m.peers.first { it.hops == 0 }.name)
        assertTrue(Capabilities.Relay in a.m.peers[0].capabilities)
    }

    /** Announcements also come back over the others, sometimes first. */
    @Test fun directNeighboursStayNear() {
        val quick = MessengerOptions(announceIntervalMs = 100)
        val (a, b, c) = listOf("Ada", "Ben", "Cem").map { node(it, quick) }
        join(a, b); join(b, c); join(a, c)
        val all = listOf(a, b, c)
        runBlocking { withTimeout(20_000) { while (all.any { n -> n.m.neighbors().size < 2 || n.m.peers.size < 2 }) delay(20) } }
        runBlocking {
            repeat(150) { // three seconds, about 30 announcements each
                for (n in all) assertEquals(listOf(0, 0), n.m.peers.map { it.hops })
                delay(20)
            }
        }
    }
    @Test fun loopbackCapacityAndReuse() {
        val hub = node("hub")
        val leaves = List(Core.MAX_LINKS) { node("leaf-$it").also { join(hub, it) } }
        val extra = node("extra")
        join(hub, extra)
        join(extra, hub)
        assertEquals(Core.MAX_LINKS, hub.m.stats.links)
        assertEquals(0, extra.m.stats.links)
        leaves.first().m.stop()
        assertEquals(Core.MAX_LINKS - 1, hub.m.stats.links)
        join(extra, hub)
        extra.m.send("connected", hub.m.localId)
        assertEquals("connected", hub.message().text)
        assertEquals(Core.MAX_LINKS, hub.m.stats.links)
    }

    @Test fun queuedBytesAreCopied() {
        val a = node("a")
        val b = node("b")
        val data = byteArrayOf(1, 2, 3)
        a.m.send(data, b.m.localId)
        data.fill(9)
        join(a, b)
        assertArrayEquals(byteArrayOf(1, 2, 3), (b.message().payload as Payload.Data).bytes)
    }

    @Test fun smallAttachmentsAreStoredBeforeDelivery() {
        val dir = kotlin.io.path.createTempDirectory().toFile()
        val a = node("a")
        val b = node("b", MessengerOptions(downloads = dir, storeDataAsFiles = true))
        join(a, b)
        val bytes = byteArrayOf(1, 2, 3)
        for (kind in listOf(MessageKind.IMAGE, MessageKind.FILE, MessageKind.DATA)) {
            val x = a.m.send(bytes, b.m.localId, kind, name = "tiny.bin")
            assertEquals(x, a.wait { it as? MeshEvent.Delivered }.transfer)
            val file = (b.message().payload as Payload.Stored).file
            assertEquals("bin", file.extension)
            assertArrayEquals(bytes, file.readBytes())
            assertTrue(file.delete())
        }
        assertTrue(dir.delete())
        for (size in listOf(30, 4096)) {
            val x = a.m.send(ByteArray(size), b.m.localId, MessageKind.FILE)
            val outcome = a.wait { e -> e.takeIf { it is MeshEvent.Failed || it is MeshEvent.Delivered } }
            assertTrue(outcome is MeshEvent.Failed && outcome.transfer == x && outcome.outgoing)
        }
    }

    @Test fun file() {
        val (a, b) = listOf("a", "b").map { node(it) }
        join(a, b)
        val bytes = Random.nextBytes(700_001)
        val f = File.createTempFile("photo", ".jpg").apply { writeBytes(bytes); deleteOnExit() }
        a.m.send(f, b.m.localId, MessageKind.IMAGE, "image/jpeg")
        val m = b.message()
        val stored = (m.payload as Payload.Stored).file
        assertArrayEquals(bytes, stored.readBytes())
        assertEquals("jpg", stored.extension)
        assertEquals(MessageKind.IMAGE, m.kind)
        assertEquals(f.name, m.name)
        stored.delete()
    }

    @Test fun longTextArrivesAsText() {
        val (a, b) = listOf("a", "b").map { node(it) }
        join(a, b)
        val s = "lorem ipsum ".repeat(500)
        a.m.send(s, b.m.localId)
        assertEquals(s, b.message().text)
    }

    @Test fun offerNeedsConsent() {
        val a = node("a")
        val b = node("b", MessengerOptions(autoAcceptLimit = 1000))
        join(a, b)
        a.m.send(ByteArray(5000), b.m.localId, MessageKind.FILE, name = "x.bin")
        val offer = b.wait { (it as? MeshEvent.Offered)?.offer }
        assertFalse(offer.accepted)
        assertEquals(5000L, offer.size)
        b.m.reject(offer)
        assertEquals(TransferFailure.REJECTED, a.wait { (it as? MeshEvent.Failed)?.reason })

        a.m.send(ByteArray(5000) { it.toByte() }, b.m.localId, MessageKind.DATA)
        b.m.accept(b.wait { (it as? MeshEvent.Offered)?.offer })
        assertEquals(5000, (b.message().payload as Payload.Data).bytes.size)
    }

    @Test fun cancelTellsTheOtherSide() {
        val a = node("a")
        val b = node("b", MessengerOptions(autoAcceptLimit = 1000))
        join(a, b)
        val x = a.m.send(ByteArray(5000), b.m.localId, MessageKind.FILE)
        b.wait { it as? MeshEvent.Offered }
        a.m.cancel(x, b.m.localId, outgoing = true)
        assertEquals(TransferFailure.CANCELLED, b.wait { (it as? MeshEvent.Failed)?.reason })
    }

    @Test fun publishAndChannels() {
        val (a, b) = listOf("a", "b").map { node(it) }
        join(a, b)
        b.m.subscribe("lab/*/temp")
        b.peer()
        a.m.publish("21.5".encodeToByteArray(), "lab/one/temp")
        val open = b.wait { it as? MeshEvent.Published }
        assertEquals(listOf("a", "lab/one/temp", "21.5", "false"), listOf(open.name, open.topic, open.data.decodeToString(), "${open.encrypted}"))

        val key = Random.nextBytes(32)
        b.m.join(key)
        a.m.publish("secret".encodeToByteArray(), "lab/two/temp", key)
        val closed = b.wait { it as? MeshEvent.Published }
        assertEquals("secret", closed.data.decodeToString())
        assertTrue(closed.encrypted)
        try { a.m.publish(ByteArray(321), "x"); fail() } catch (e: MeshException) { assertEquals(MeshException.TOO_BIG, e.code) }
    }

    @Test fun publicationsReachEverybodyAtOnceAndAreCounted() {
        val (a, b, c) = listOf("a", "b", "c").map { node(it) }
        for (n in listOf(b, c)) n.m.subscribe("**")
        join(a, b); join(b, c)
        a.peer()
        // Nobody has heard of the author yet, so the publication brings along what is needed to check it.
        val help = ByteArray(240) { it.toByte() }
        a.reaches(1, a.m.publish(help, "sos", urgent = true))
        for (n in listOf(b, c)) {
            val p = n.wait { it as? MeshEvent.Published }
            assertEquals(a.m.localId, p.from)
            assertArrayEquals(help, p.data)
            assertTrue(p.urgent)
        }
        join(a, c)
        a.m.publish("hello".encodeToByteArray(), "chat/public")
        assertFalse(b.wait { it as? MeshEvent.Published }.urgent)
    }

    /** A neighbour that is connected but has not said who it is gets a publication a moment later, and the count grows. */
    @Test fun aPublicationWaitsForANewNeighbour() {
        val a = node("a")
        assertEquals("nobody there", 0, a.m.publish(byteArrayOf(1), "x").passedTo)
        lateinit var thread: Executor
        val loop = LoopbackTransport()
        val b = Messenger(Identity.random(), "b", object : LinkTransport by loop {
            override fun start(host: LinkHost, executor: ScheduledExecutorService) { thread = executor; loop.start(host, executor) }
        }).also { open += it }
        b.start()
        b.subscribe("**")
        val go = CountDownLatch(1)
        thread.execute { go.await() } // b is busy
        val joining = Thread { LoopbackTransport.connect(a.t, loop) }.apply { start() }
        runBlocking { withTimeout(20_000) { while (a.m.stats.links == 0) delay(5) } }
        val p = a.m.publish("hello".encodeToByteArray(), "x")
        assertEquals(0, p.passedTo)
        go.countDown()
        joining.join()
        assertEquals(MeshEvent.PassedOn(p.number, 1, b.localId), a.wait { it as? MeshEvent.PassedOn })
        val got = runBlocking { withTimeout(20_000) { b.events.mapNotNull { it as? MeshEvent.Published }.first() } }
        assertEquals("hello", got.data.decodeToString())
    }

    /** "Delivered" is a promise, so it must not come if the file could not be stored. */
    @Test fun senderLearnsThatAFileWasNotStored() {
        val folder = File.createTempFile("full", "").apply { delete(); mkdirs() }
        val (a, b) = listOf(node("a"), node("b", MessengerOptions(downloads = folder)))
        join(a, b)
        a.peer()
        folder.delete() // nothing can be created there any more
        val x = a.m.send(ByteArray(50_000), b.m.localId, MessageKind.IMAGE, name = "photo.jpg")
        val end = a.wait { e -> e.takeIf { it is MeshEvent.Delivered || it is MeshEvent.Failed } }
        assertEquals(MeshEvent.Failed(b.m.localId, x, true, TransferFailure.REJECTED), end)
    }

    /** Both sides connected at the same moment: one of the two links goes, and messages still arrive. */
    @Test fun aSpareLinkIsClosed() {
        val (a, b) = listOf("a", "b").map { node(it) }
        join(a, b); join(b, a)
        // Mostly at once. If one side decides before the other has heard who is there, the core needs a minute.
        runBlocking { withTimeout(80_000) { while (a.m.stats.links != 1 || b.m.stats.links != 1) delay(20) } }
        a.m.send("still there", b.m.localId)
        assertEquals("still there", b.message().text)
        b.reaches(1, b.m.publish(byteArrayOf(1), "x"))
    }

    @Test fun position() {
        val (a, b) = listOf("a", "b").map { node(it) }
        join(a, b)
        a.peer()
        val sent = Position(Position.Fix(40.758, -73.9855, 5.0, 2.0), -60)
        a.m.send(sent, b.m.localId) // only sets up encryption
        a.wait { it as? MeshEvent.Secured }
        a.m.send(sent, b.m.localId)
        val got = b.wait { (it as? MeshEvent.Located)?.position }
        assertEquals(40.758, got.fix!!.latitude, 1e-6)
        assertEquals(-73.9855, got.fix!!.longitude, 1e-6)
        assertEquals(2.0, got.fix!!.age, 0.0)
        assertEquals(-60, got.signal)
        assertFalse(got.stopped)
        val d = got.fix!!.directionTo(Position.Fix(40.768, -73.9855, 5.0))
        assertEquals(1112.0, d.distance, 2.0)
        assertEquals(0.0, d.bearing, 0.1)
        assertTrue(Position.decode(Position(stopped = true).encode())!!.stopped)
        assertNull(Position.decode(byteArrayOf(9, 9)))
    }

    @Test fun streamPackets() {
        val (a, b) = listOf("a", "b").map { node(it) }
        join(a, b)
        b.peer()
        b.m.subscribe("live/public")
        a.m.publish(StreamPacket(Codec.OPUS, 0, 1, 2, ByteArray(StreamPacket.MAX)), "live/public")
        assertEquals(312, StreamPacket.decode(b.wait { it as? MeshEvent.Published }.data)!!.data.size)

        a.peer()
        val p = StreamPacket(Codec.OPUS, StreamPacket.START, 65535, 7, byteArrayOf(1, -2, 3))
        try { a.m.send(p, b.m.localId) } catch (e: MeshException) { assertEquals(MeshException.NO_SESSION, e.code) }
        a.wait { it as? MeshEvent.Secured }
        a.m.send(p, b.m.localId)
        val got = b.wait { (it as? MeshEvent.Stream)?.packet }
        assertEquals(listOf(Codec.OPUS, 65535, 7, true, false), listOf(got.codec, got.stream, got.seq, got.isStart, got.isEnd))
        assertArrayEquals(p.data, got.data)
        assertNull(StreamPacket.decode(byteArrayOf(1, 2, 3)))
    }

    @Test fun jitterBuffer() {
        val j = JitterBuffer(2)
        fun packet(seq: Int, flags: Int = 0) = StreamPacket(Codec.OPUS, flags, 1, seq, byteArrayOf(seq.toByte()))
        fun pop() = when (val p = j.pop()) { is JitterBuffer.Pop.Packet -> "${p.data.firstOrNull()}"; else -> p.toString() }
        j.push(packet(1))
        assertEquals("Wait", pop())
        j.push(packet(0))
        j.push(packet(3, StreamPacket.END))
        assertEquals(listOf("0", "1", "Lost", "3", "Done"), List(5) { pop() })
    }

    @Test fun identity() {
        val seed = ByteArray(32) { it.toByte() }
        assertEquals(Identity(seed).id, Identity(seed).id)
        assertEquals(32, Identity.random().id.hex.length)
        assertNull(PeerId.parse("nope"))
        assertNotNull(PeerId.parse("0123456789ABCDEF0123456789abcdef"))
        assertEquals("0123 4567 89ab cdef 0123 4567 89ab cdef", PeerId.parse("0123456789ABCDEF0123456789abcdef")!!.grouped)
        try { Identity(ByteArray(3)); fail() } catch (_: IllegalArgumentException) {}
    }
}
