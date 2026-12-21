package technology.tiny.bluetoothmessaging

import android.os.SystemClock
import android.util.Log
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assume.assumeTrue
import org.junit.Test
import kotlin.random.Random

/**
 * Measures a real connection. Needs a peer that runs `bluetooth-messaging --name desk listen --echo`, and the
 * nearby-devices permissions, so it only runs when asked. With `-e only <first 8 digits of an ID>` the phone
 * does not advertise and connects to that device alone; `peer` may then be somebody behind it. With
 * `-e direct 1` it waits until the peer is a direct neighbour:
 *
 *     adb shell am instrument -w -e peer desk -e class technology.tiny.bluetoothmessaging.RadioTest \
 *         technology.tiny.bluetoothmessaging.test/androidx.test.runner.AndroidJUnitRunner
 */
class RadioTest {
    private val arguments = InstrumentationRegistry.getArguments()
    private fun say(s: String) { Log.i("RadioTest", s); println(s) }
    private fun now() = SystemClock.elapsedRealtime()

    @Test fun measure() = runBlocking {
        val name = arguments.getString("peer")
        assumeTrue("no peer given", name != null)
        val kb = arguments.getString("kb")?.toInt() ?: 200
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val t = BleTransport(context).also { it.only = arguments.getString("only") }
        val m = Messenger(Identity.random(), "test", t, MessengerOptions(downloads = context.cacheDir))
        val scope = CoroutineScope(Dispatchers.Default)
        val found = CompletableDeferred<Peer>()
        val delivered = HashMap<Int, CompletableDeferred<Long>>()
        var echo = CompletableDeferred<Long>()
        var firstByte = 0L
        var stuck = 0
        val start = now()
        fun wanted(p: Peer) { if (p.name == name && (p.hops == 0 || arguments.getString("direct") == null)) found.complete(p) }
        scope.launch {
            m.events.collect { e ->
                when (e) {
                    is MeshEvent.Bluetooth -> say("bluetooth ${e.state}")
                    is MeshEvent.PeerUp -> { say("${now() - start} ms: ${e.peer.name}, ${e.peer.hops} hops"); wanted(e.peer) }
                    is MeshEvent.PeerUpdated -> { say("${now() - start} ms: ${e.peer.name} now ${e.peer.hops} hops"); wanted(e.peer) }
                    is MeshEvent.PeerDown -> say("${now() - start} ms: lost ${e.id.short}")
                    is MeshEvent.Delivered -> synchronized(delivered) { delivered.getOrPut(e.transfer) { CompletableDeferred() } }.complete(now())
                    is MeshEvent.Offered -> firstByte = now()
                    is MeshEvent.Message -> echo.complete(now())
                    is MeshEvent.Failed -> say("failed: ${e.reason}")
                    is MeshEvent.OtherVersion -> say("${now() - start} ms: somebody speaks ${if (e.newer) "a newer" else "an older"} version")
                    else -> {}
                }
            }
        }
        scope.launch { // shows whether anything still arrives when a transfer stands still
            while (true) { delay(5000); m.stats.let { say("${now() - start} ms: received ${it.received}, sent ${it.sent}, repeated ${it.retransmits}, duplicates ${it.duplicates}, invalid ${it.invalid}") }; t.report().forEach(::say) }
        }
        suspend fun confirmed(x: Int) = withTimeout(120_000) { synchronized(delivered) { delivered.getOrPut(x) { CompletableDeferred() } }.await() }
        m.start()
        try {
            val p = withTimeout(60_000) { found.await() }
            say("found after ${now() - start} ms")
            confirmed(m.send("warm-up", p.id))
            withTimeout(20_000) { echo.await() }
            suspend fun text(what: String) {
                echo = CompletableDeferred()
                val t = now()
                val d = confirmed(m.send(what, p.id)) - t
                val e = withTimeout(20_000) { echo.await() } - t
                say("text: confirmed after $d ms, answer after $e ms")
            }
            /** A text follows every file, also one that got stuck: does anything still get through? */
            suspend fun file(what: String, body: suspend () -> Unit) {
                try { body() } catch (_: TimeoutCancellationException) { stuck++; say("STUCK: $what") }
                try { text("after $what") } catch (_: TimeoutCancellationException) { stuck++; say("STUCK: text after $what") }
            }
            for (i in 1..5) text("ping $i")
            for (i in 1..2) file("file $i") {
                val t = now()
                val s = (confirmed(m.send(Random.nextBytes(kb * 1000), p.id, MessageKind.FILE, "application/x-benchmark", "x.bin")) - t) / 1000.0
                say("sent %d KB in %.1f s = %.1f KB/s".format(kb, s, kb / s))
            }
            file("file back") {
                echo = CompletableDeferred()
                confirmed(m.send(Random.nextBytes(kb * 1000), p.id, MessageKind.FILE, "application/octet-stream", "x.bin"))
                val s = (withTimeout(120_000) { echo.await() } - firstByte) / 1000.0
                say("received %d KB in %.1f s = %.1f KB/s".format(kb, s, kb / s))
            }
            say("${m.stats}")
            assertEquals("stuck", 0, stuck)
        } finally {
            scope.cancel()
            m.close()
            context.cacheDir.listFiles()?.forEach { it.delete() }
        }
    }
}
