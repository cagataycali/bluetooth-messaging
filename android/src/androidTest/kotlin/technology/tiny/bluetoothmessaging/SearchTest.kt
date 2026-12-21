package technology.tiny.bluetoothmessaging

import android.bluetooth.BluetoothManager
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.os.ParcelUuid
import android.os.SystemClock
import android.util.Log
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicIntegerArray

/**
 * Does the search of this phone work, and does it hear our app on others? Counts advertisements with our service, and
 * as a control those that Apple devices send for apps in the background, also per bit of their mask: one that only
 * counts while a Mac or an iPhone of yours offers our service is [LockedIPhones.BIT]. Says nothing about who sends them.
 *
 *     adb shell am instrument -w -e seconds 30 -e class technology.tiny.bluetoothmessaging.SearchTest \
 *         technology.tiny.bluetoothmessaging.test/androidx.test.runner.AndroidJUnitRunner
 */
class SearchTest {
    @Test fun count() {
        val seconds = InstrumentationRegistry.getArguments().getString("seconds")?.toLong()
        assumeTrue("not asked for", seconds != null)
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val scanner = context.getSystemService(BluetoothManager::class.java).adapter.bluetoothLeScanner
        val filters = mapOf(
            "our service" to ScanFilter.Builder().setServiceUuid(ParcelUuid(UUID.fromString("DEEA7EB2-D4B1-4386-BFD9-FF5F948EBB5B"))).build(),
            "Apple apps in the background" to ScanFilter.Builder().setManufacturerData(LockedIPhones.APPLE, byteArrayOf(1)).build(),
        )
        // The same kind of search as in BleTransport while the screen is off.
        val settings = ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_POWER).build()
        val counts = filters.mapValues { AtomicInteger() }
        val bits = AtomicIntegerArray(128)
        val blocks = ConcurrentHashMap<String, Int>()
        val callbacks = filters.map { (what, filter) ->
            object : ScanCallback() {
                override fun onScanResult(type: Int, r: ScanResult) {
                    counts[what]!!.incrementAndGet()
                    for (data in apple(r.scanRecord?.bytes ?: return)) {
                        if (data.isNotEmpty()) blocks.merge("type ${data[0]}, ${data.size} bytes", 1, Int::plus)
                        for (b in LockedIPhones.bits(data)) bits.incrementAndGet(b)
                    }
                }
                override fun onScanFailed(code: Int) { say("$what: failed, $code") }
            }.also { scanner.startScan(listOf(filter), settings, it) }
        }
        val end = SystemClock.elapsedRealtime() + seconds!! * 1000
        while (SystemClock.elapsedRealtime() < end) Thread.sleep(100) // a sleeping phone stops the clock of a longer sleep
        callbacks.forEach(scanner::stopScan)
        for ((what, n) in counts) say("$what: $n in $seconds s")
        say("Apple's blocks: $blocks")
        say("per bit: " + (0..127).filter { bits[it] > 0 }.joinToString { "$it: ${bits[it]}" }.ifEmpty { "none set" })
    }
    /** The blocks with Apple's number, straight from the packet: Android hands over several as one. */
    private fun apple(b: ByteArray): List<ByteArray> = buildList {
        var i = 0
        while (i < b.size && b[i].toInt() and 0xff != 0) {
            val end = i + 1 + (b[i].toInt() and 0xff)
            if (end <= b.size && end >= i + 4 && b[i + 1] == 0xff.toByte() && b[i + 2] == 0x4c.toByte() && b[i + 3] == 0.toByte()) add(b.copyOfRange(i + 4, end))
            i = end
        }
    }
    private fun say(s: String) { Log.i("SearchTest", s); println(s) }
}
