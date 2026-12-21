package technology.tiny.bluetoothmessaging

import android.bluetooth.BluetoothManager
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.os.ParcelUuid
import android.util.Log
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.util.UUID

/**
 * Finds [LockedIPhones.BIT] with an iPhone of your own. Start it while our app is open on the iPhone, wait for
 * "found it", then lock the iPhone. `iphone` is the first 8 digits of its ID. Everything that other devices
 * send is ignored and not logged.
 *
 *     adb shell am instrument -w -e iphone 0123abcd -e class technology.tiny.bluetoothmessaging.LockedIPhoneTest \
 *         technology.tiny.bluetoothmessaging.test/androidx.test.runner.AndroidJUnitRunner
 */
class LockedIPhoneTest {
    @Test fun readTheBit() {
        val arguments = InstrumentationRegistry.getArguments()
        val wanted = arguments.getString("iphone")
        assumeTrue("no iPhone given", wanted != null)
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val scanner = context.getSystemService(BluetoothManager::class.java).adapter.bluetoothLeScanner
        val service = ParcelUuid(UUID.fromString("DEEA7EB2-D4B1-4386-BFD9-FF5F948EBB5B"))
        var address: String? = null
        var last: List<Int>? = null
        val callback = object : ScanCallback() {
            override fun onScanResult(type: Int, r: ScanResult) {
                val record = r.scanRecord ?: return
                if (record.serviceUuids?.contains(service) == true && record.deviceName == wanted && address != r.device.address) {
                    address = r.device.address // stays the same when the iPhone is locked, for some minutes
                    say("found it, lock the iPhone now")
                }
                if (r.device.address != address) return
                val bits = LockedIPhones.bits(record.getManufacturerSpecificData(LockedIPhones.APPLE))
                if (bits.isNotEmpty() && bits != last) { last = bits; say("bits $bits") }
            }
        }
        scanner.startScan(listOf(
            ScanFilter.Builder().setServiceUuid(service).build(),
            ScanFilter.Builder().setManufacturerData(LockedIPhones.APPLE, byteArrayOf(1)).build(),
        ), ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build(), callback)
        Thread.sleep((arguments.getString("seconds")?.toLong() ?: 120) * 1000)
        scanner.stopScan(callback)
        say(if (address == null) "this iPhone was not seen" else "done, last bits $last")
    }
    private fun say(s: String) { Log.i("LockedIPhoneTest", s) }
}
