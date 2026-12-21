package technology.tiny.mesh

import android.app.Application
import android.location.Location
import android.os.SystemClock
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import technology.tiny.bluetoothmessaging.Codec
import technology.tiny.bluetoothmessaging.HelpAnswer
import technology.tiny.bluetoothmessaging.HelpCall
import technology.tiny.bluetoothmessaging.Identity
import technology.tiny.bluetoothmessaging.LoopbackTransport
import technology.tiny.bluetoothmessaging.MeshEvent
import technology.tiny.bluetoothmessaging.MeshException
import technology.tiny.bluetoothmessaging.Messenger
import technology.tiny.bluetoothmessaging.MessengerOptions
import technology.tiny.bluetoothmessaging.Payload
import technology.tiny.bluetoothmessaging.PeerId
import technology.tiny.bluetoothmessaging.Position
import technology.tiny.bluetoothmessaging.SafeNotice
import technology.tiny.bluetoothmessaging.StreamPacket
import java.io.File
import kotlin.math.PI
import kotlin.math.sin

/** The app with pretended people instead of Bluetooth, in a process and with chats of its own. */
class DemoActivity : MainActivity()

fun createDemo(app: Application): AppModel? {
    return if (Application.getProcessName().endsWith(":demo")) demoModel(app) else null
}
fun demoModel(app: Application): AppModel {
    val transport = LoopbackTransport()
    val model = AppModel(app, transport)
    model.rename("Demo")
    model.start()
    model.finder.me = Location("demo").apply { latitude = 41.0082; longitude = 28.9784; accuracy = 6f; time = System.currentTimeMillis(); elapsedRealtimeNanos = SystemClock.elapsedRealtimeNanos() }
    DemoPeers(app).join(transport)
    return model
}

/** Answers every message with a copy and repeats live voice and video like a parrot. "talk" makes it talk first. */
private class DemoPeers(private val app: Application) {
    private val scope = CoroutineScope(Dispatchers.Default)

    fun join(app: LoopbackTransport) {
        val (ada, ben, cem, dilek, eda, finn) = listOf("Ada", "Ben", "Cem", "Dilek", "Eda", "Finn").map(::peer)
        val sensor = peer("Kitchen sensor")
        for ((a, b) in listOf(app to ada, app to ben, app to sensor, ada to cem, ada to dilek, ben to eda, dilek to finn, ada to ben)) LoopbackTransport.connect(a, b)
    }
    private operator fun <T> List<T>.component6() = this[5]

    private fun peer(name: String): LoopbackTransport {
        val t = LoopbackTransport()
        val m = Messenger(Identity.random(), name, t, MessengerOptions(announceIntervalMs = 5000, downloads = File(app.cacheDir, "demo")))
        m.start()
        for (t in listOf(HelpCall.TOPIC, HelpAnswer.TOPIC, SafeNotice.TOPIC)) m.subscribe(t)
        // Dilek practises a call for help, and Eda says that she is safe. Nobody here ever makes a real call.
        if (name == "Dilek" || name == "Eda") scope.launch {
            var n = 0
            while (true) {
                delay(5000)
                val data = if (name == "Eda") SafeNotice(time = began, battery = 64, practice = true).encode() else HelpCall(
                    HelpCall.Kind.PRACTICE, ++n, setOf(HelpCall.Need.HURT, HelpCall.Need.TRAPPED), people = 3, since = began, battery = 41, next = 10,
                    place = Position.Fix(41.0121, 28.9830, 12.0, 30.0), floor = -1, language = "en", text = "Behind the stairs. We are knocking.").encode()
                try { m.publish(data, if (name == "Eda") SafeNotice.TOPIC else HelpCall.TOPIC) } catch (_: MeshException) {}
            }
        }
        scope.launch { m.events.collect { if (it is MeshEvent.Published) react(name, m, it) else answer(m, it) } }
        // A position that does not move, 80 m to 2 km away. Not everybody shares it.
        val fix = mapOf("Ada" to Position.Fix(41.0089, 28.9787, 5.0), "Cem" to Position.Fix(41.0040, 28.9860, 9.0), "Finn" to Position.Fix(41.0190, 28.9600, 12.0))[name]
        if (fix != null) scope.launch {
            while (true) {
                for (p in m.peers) if (p.name == "Demo") try { m.send(Position(fix, -62), p.id) } catch (_: MeshException) {}
                delay(2000)
            }
        }
        return t
    }

    private val began = System.currentTimeMillis() / 1000 - 300
    /** Ben and Cem react to a practice call, but to nothing else. */
    private fun react(name: String, m: Messenger, e: MeshEvent.Published) {
        if (e.topic != HelpCall.TOPIC) return
        val c = HelpCall.decode(e.data)?.takeIf { it.kind == HelpCall.Kind.PRACTICE } ?: return
        val a = when (name) { "Ben" -> HelpAnswer(HelpAnswer.Kind.ON_THE_WAY, e.from, c.counter, 10); "Cem" -> HelpAnswer(HelpAnswer.Kind.READ, e.from, c.counter); else -> return }
        if (e.name == "Demo" && answered.add(name)) m.publish(a.encode(), HelpAnswer.TOPIC)
    }
    private val answered = java.util.Collections.synchronizedSet(HashSet<String>())

    private val recorded = HashMap<Int, MutableList<StreamPacket>>()
    private fun answer(m: Messenger, e: MeshEvent) {
        when (e) {
            is MeshEvent.Message -> {
                val to = e.message.from
                val text = e.message.text
                if (text != null) {
                    if (text.startsWith("talk", true)) scope.launch(Dispatchers.IO) { talk(m, to) } else m.send(if (text.startsWith("geo:")) text else "You said: $text", to)
                } else (e.message.payload as? Payload.Stored)?.let { m.send(it.file, to, e.message.kind, e.message.mime, e.message.name) }
            }
            is MeshEvent.Stream -> when (e.packet.codec) {
                Codec.TEXT -> try { m.send(StreamPacket(Codec.TEXT, e.packet.flags, e.packet.stream xor 1, e.packet.seq, e.packet.data.reversedText()), e.from) } catch (_: MeshException) {}
                Codec.CONTROL -> {}
                else -> {
                    val all = recorded.getOrPut(e.packet.stream) { ArrayList() }
                    if (all.lastOrNull()?.isEnd != true) { all += e.packet; if (e.packet.isEnd) scope.launch { parrot(m, e.from, all.toList()) } }
                }
            }
            else -> {}
        }
    }
    private fun ByteArray.reversedText() = decodeToString().reversed().encodeToByteArray()
    private suspend fun parrot(m: Messenger, to: PeerId, packets: List<StreamPacket>) {
        delay(800)
        val voice = packets[0].codec == Codec.OPUS
        for (p in packets) {
            try { m.send(StreamPacket(p.codec, p.flags, p.stream xor 1, p.seq, p.data), to) } catch (_: MeshException) {}
            if (voice) delay(60) else if (!p.hasMore) delay(100)
        }
    }
    /** Four seconds of a tune and a moving picture. */
    private fun talk(m: Messenger, to: PeerId) {
        val voice = OpusEncoder()
        val video = H264Encoder()
        val frames = ArrayList<ByteArray>()
        var seq = 0
        var picture = 0
        fun send(p: StreamPacket) { try { m.send(p, to) } catch (_: MeshException) {} }
        for (i in 0 until 200) {
            val hz = listOf(262, 330, 392, 523)[i / 25 % 4]
            frames += voice.encode(ShortArray(Voice.FRAME) { (sin(2 * PI * hz * (i * Voice.FRAME + it) / Voice.RATE) * 6000).toInt().toShort() })
            while (frames.size >= 3) { send(StreamPacket(Codec.OPUS, if (seq == 0) StreamPacket.START else 0, 100, seq++, Voice.pack(frames.take(3)))); frames.subList(0, 3).clear() }
            if (i % 5 == 0) for (f in video.encode(i * 20_000L) { testPicture(it, i) }) for (at in f.data.indices step StreamPacket.MAX) {
                val end = minOf(at + StreamPacket.MAX, f.data.size)
                send(StreamPacket(Codec.H264, (if (picture == 0) StreamPacket.START else 0) or (if (f.key) StreamPacket.KEY else 0) or (if (end < f.data.size) StreamPacket.MORE else 0), 101, picture++, f.data.copyOfRange(at, end)))
            }
            Thread.sleep(20)
        }
        send(StreamPacket(Codec.OPUS, StreamPacket.END, 100, seq, ByteArray(0)))
        send(StreamPacket(Codec.H264, StreamPacket.END, 101, picture, ByteArray(0)))
        voice.close()
        video.close()
    }
}

/** A light square that wanders over a dark gradient. */
fun testPicture(i: android.media.Image, t: Int) {
    for (p in 0..2) {
        val half = if (p == 0) 1 else 2
        val d = i.planes[p]
        for (y in 0 until i.height / half) for (x in 0 until i.width / half) {
            val bx = (t * 2) % 180
            val inside = x * half in bx..bx + 60 && y * half in 120..180
            d.buffer.put(y * d.rowStride + x * d.pixelStride, when (p) { 0 -> if (inside) 220 else 40 + y * half / 4; 1 -> 150; else -> 90 }.toByte())
        }
    }
}
