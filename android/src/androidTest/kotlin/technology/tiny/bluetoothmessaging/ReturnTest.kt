package technology.tiny.bluetoothmessaging

import android.os.SystemClock
import android.util.Log
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

/**
 * Somebody walks away and comes back: how long until the two phones are connected again? `peer` is the first 8 digits
 * of the other one's ID, `away` the seconds without Bluetooth, one after the other. The identity stays the same; the
 * Bluetooth address is up to Android.
 *
 *     adb shell am instrument -w -e peer 0123abcd -e away 60,300 -e class technology.tiny.bluetoothmessaging.ReturnTest \
 *         technology.tiny.bluetoothmessaging.test/androidx.test.runner.AndroidJUnitRunner
 */
class ReturnTest {
    /** By the clock: while the phone sleeps, the time of [delay] stands still. */
    private suspend fun wait(seconds: Long) { val end = SystemClock.elapsedRealtime() + seconds * 1000; while (SystemClock.elapsedRealtime() < end) delay(100) }
    private fun say(s: String) { Log.i("ReturnTest", s); println(s) }

    @Test fun comesBack() = runBlocking {
        val arguments = InstrumentationRegistry.getArguments()
        val away = arguments.getString("away")?.split(',')?.map { it.toLong() }
        assumeTrue("not asked for", away != null)
        val wanted = arguments.getString("peer")!!
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val t = BleTransport(context)
        val m = Messenger(Identity.random(), "test", t, MessengerOptions(downloads = context.cacheDir))
        val scope = CoroutineScope(Dispatchers.Default)
        scope.launch {
            m.events.collect { e ->
                when (e) {
                    is MeshEvent.PeerUp -> if (e.peer.id.short == wanted) say("there, ${e.peer.hops} hops")
                    is MeshEvent.PeerDown -> if (e.id.short == wanted) say("lost")
                    else -> {}
                }
            }
        }
        var missed = 0
        try {
            for (seconds in listOf(0L) + away!!) {
                if (seconds > 0) {
                    say("Bluetooth off for $seconds s")
                    m.stop()
                    wait(seconds)
                }
                val began = SystemClock.elapsedRealtime()
                say("Bluetooth on")
                m.start()
                // The core may still remember the peer, so only a link counts.
                val back = withTimeoutOrNull(180_000) { while (!m.neighbors().any { it.short == wanted }) delay(100); SystemClock.elapsedRealtime() - began }
                if (back == null) { missed++; say("not connected within 180 s") } else say("connected after $back ms")
                wait(60)
                t.report().forEach(::say)
            }
            assertTrue("missed $missed times", missed == 0)
        } finally {
            scope.cancel()
            m.close()
        }
    }
}
