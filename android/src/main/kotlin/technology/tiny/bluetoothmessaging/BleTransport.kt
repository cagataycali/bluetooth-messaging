package technology.tiny.bluetoothmessaging

import android.Manifest
import android.annotation.SuppressLint
import android.app.AlarmManager
import android.app.PendingIntent
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothGattServer
import android.bluetooth.BluetoothGattServerCallback
import android.bluetooth.BluetoothGattService
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.BluetoothStatusCodes
import android.bluetooth.le.AdvertiseCallback
import android.bluetooth.le.AdvertiseData
import android.bluetooth.le.AdvertiseSettings
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.ParcelUuid
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import java.util.UUID
import java.util.concurrent.Callable
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

/**
 * Scans, advertises, connects and accepts connections at the same time, so any two devices running the
 * library find each other without either one being "the server".
 *
 * The app must hold the permissions in [permissions]; without them the state is
 * [BluetoothState.UNAUTHORIZED] until [Messenger.start] is called again.
 */
@SuppressLint("MissingPermission") // checked in usable(); a later loss arrives as a SecurityException, see guard()
class BleTransport(context: Context) : LinkTransport {
    /** What went over one link. [came] counts in Android's thread, [taken] in ours: they differ if ours is stuck. */
    private class Count {
        @Volatile var came = 0
        var taken = 0; var bytesIn = 0L; var lastIn = 0L
        var out = 0; var bytesOut = 0L; var lastOut = 0L
        fun took(f: ByteArray) { taken++; bytesIn += f.size; lastIn = now() }
        fun sent(f: ByteArray) { out++; bytesOut += f.size; lastOut = now() }
        override fun toString(): String {
            fun ago(t: Long) = if (t == 0L) "never" else "%.1f s ago".format((now() - t) / 1000.0)
            return "in $came/$taken frames, $bytesIn bytes, last ${ago(lastIn)}; out $out frames, $bytesOut bytes, last ${ago(lastOut)}"
        }
    }
    private abstract class Line {
        val count = Count()
        /** The peer has said who it is. One with another version of the protocol never does. */
        var known = false
        var held: ByteArray? = null // a frame the Bluetooth stack could not take yet
        var busySince = 0L          // a frame is under way; Android tells us when it takes the next one
        /** Looks, one every two seconds, since the last frame went out while more wait. Not the time, because the phone may have slept. */
        var looks = 0
        fun sent(f: ByteArray) { held = null; busySince = now(); looks = 0; count.sent(f) }
    }
    private class Outbound(val device: BluetoothDevice) : Line() {
        var gatt: BluetoothGatt? = null
        var rx: BluetoothGattCharacteristic? = null
        var link: Int? = null
        var mtu = 23
        var fast = false
        var discovering = false
        var locked = false          // perhaps a locked iPhone of ours, perhaps a stranger's device
        val started = now()
    }
    private class Inbound(val device: BluetoothDevice, val link: Int) : Line()

    private val context = context.applicationContext
    private val manager = context.getSystemService(BluetoothManager::class.java)
    private val adapter: BluetoothAdapter? = manager?.adapter
    private val power = context.getSystemService(PowerManager::class.java)
    private val wake = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "bluetooth-messaging:transfer").apply { setReferenceCounted(false) }

    /** For measurements: nobody can connect to us, and we connect only to the peer whose ID starts like this. */
    internal var only: String? = null

    // Only touched on the messenger's thread.
    private var host: LinkHost? = null
    private lateinit var executor: ScheduledExecutorService
    private var server: BluetoothGattServer? = null
    private var tx: BluetoothGattCharacteristic? = null
    private var up = false
    private var advertising = false
    private val outbound = LinkedHashMap<String, Outbound>()
    private val inbound = LinkedHashMap<String, Inbound>()
    private val mtus = HashMap<String, Int>() // of the radio connection, so it counts for both roles
    /** Subscribed, but the size of a frame is not settled yet. What they send until then waits here. */
    private val early = HashMap<String, MutableList<ByteArray>>()
    /** Links of others that we gave up without being able to end them. From this time on their next frame opens them again. */
    private val resting = HashMap<String, Long>()
    /** Links replaced because Android stopped taking frames, and links of [resting] that came back. */
    private var stalls = 0; private var restored = 0
    private val peerOf = HashMap<String, PeerId>()
    private val retryAfter = HashMap<String, Long>()
    private val failures = HashMap<String, Int>()
    private val iPhones = LockedIPhones()
    private var housekeeping: ScheduledFuture<*>? = null
    private var traffic = 0
    private var phase = 0
    private var quiet = 0
    private var measuring = false
    private var aloneSince = 0L
    private var scanMode: Int? = null // null: not scanning
    private var scanSince = 0L
    private val scanStarts = ArrayDeque<Long>()
    /** Android says nothing when it ignores a search, so count what we asked for and what came. */
    private var starts = 0; private var postponed = 0; private var results = 0

    // ---- LinkTransport ----

    override fun start(host: LinkHost, executor: ScheduledExecutorService) {
        if (this.host == null) {
            this.host = host
            this.executor = executor
            val f = IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED)
            context.registerReceiver(adapterChanged, f)
            if (Build.VERSION.SDK_INT >= 33) context.registerReceiver(renewal, IntentFilter(RENEW), Context.RECEIVER_NOT_EXPORTED)
            else context.registerReceiver(renewal, IntentFilter(RENEW))
            renewLater()
            housekeeping = executor.scheduleWithFixedDelay({ guard { tidy() } }, TICK, TICK, TimeUnit.MILLISECONDS)
        }
        guard { refresh() }
    }

    override fun stop() {
        if (host == null) return
        guard { down() }
        housekeeping?.cancel(false)
        context.unregisterReceiver(adapterChanged)
        context.unregisterReceiver(renewal)
        alarms?.cancel(renewIntent)
        host = null
    }

    override fun flush(link: Int) = guard {
        outbound.values.firstOrNull { it.link == link }?.let(::write) ?: inbound.values.firstOrNull { it.link == link }?.let(::notify)
    }

    /** For measurements: one line per link, with its traffic and what it is waiting for. */
    internal fun report(): List<String> = executor.submit(Callable {
        fun waits(since: Long, held: ByteArray?) = (if (since != 0L) ", sending for ${now() - since} ms" else "") + if (held != null) ", one frame held" else ""
        outbound.values.filter { it.link != null }.map { "link ${it.link} as central: ${it.count}${waits(it.busySince, it.held)}" } +
            inbound.values.map { "link ${it.link} as peripheral: ${it.count}${waits(it.busySince, it.held)}" } +
            "links replaced: $stalls, links opened again: $restored; search ${if (scanMode == null) "off" else "on"}, ${search()}"
    }).get()

    override fun close(link: Int) = guard {
        log { "giving up link $link" }
        inbound.values.firstOrNull { it.link == link }?.let {
            // Only the other side can end this one properly, and it would connect again at once.
            unsubscribed(it.device)
            resting[it.device.address] = now() + 10_000
            return@guard
        }
        val o = outbound.values.firstOrNull { it.link == link } ?: return@guard
        drop(o, failed = false)
        // A link to somebody we know that has died is worth another try right away; a spare one or a silent stranger is not.
        val peer = peerOf[o.device.address]
        if (peer == null || host?.isLinked(peer) == true) retryAfter[o.device.address] = now() + 30_000
    }

    override fun identified(link: Int, peer: PeerId) {
        inbound.values.firstOrNull { it.link == link }?.known = true
        val o = outbound.values.firstOrNull { it.link == link } ?: return
        o.known = true
        peerOf[o.device.address] = peer
        failures.remove(o.device.address)
    }

    override fun measureSignal(on: Boolean) { measuring = on }

    // ---- State ----

    private val adapterChanged = object : BroadcastReceiver() {
        override fun onReceive(c: Context, i: Intent) = post { refresh() }
    }

    /**
     * While the phone sleeps our timers stand still, and after half an hour Android reduces a search to what
     * other apps happen to find. This alarm also works in Doze and starts the search again in time.
     */
    private val renewal = object : BroadcastReceiver() {
        override fun onReceive(c: Context, i: Intent) {
            wake.acquire(5000)
            post { renewLater(); tidy() }
        }
    }
    private val alarms = context.getSystemService(AlarmManager::class.java)
    private val renewIntent by lazy {
        PendingIntent.getBroadcast(this.context, 0, Intent(RENEW).setPackage(this.context.packageName), PendingIntent.FLAG_IMMUTABLE)
    }
    private fun renewLater() = alarms?.setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, now() + 25 * 60_000, renewIntent)

    private fun usable(): BluetoothState = when {
        adapter == null || !context.packageManager.hasSystemFeature(PackageManager.FEATURE_BLUETOOTH_LE) -> BluetoothState.UNSUPPORTED
        permissions.any { context.checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED } -> BluetoothState.UNAUTHORIZED
        adapter.state == BluetoothAdapter.STATE_ON -> BluetoothState.ON
        adapter.state == BluetoothAdapter.STATE_TURNING_ON -> BluetoothState.STARTING
        else -> BluetoothState.OFF
    }

    private fun refresh() {
        val s = usable()
        if (s == BluetoothState.ON && !up) {
            up = true
            aloneSince = now()
            serve()
            scan()
        } else if (s != BluetoothState.ON && up) down()
        host?.bluetooth(s)
    }

    private fun down() {
        up = false
        scanStop()
        runCatching { adapter?.bluetoothLeAdvertiser?.stopAdvertising(advertiser) }
        advertising = false
        for (o in outbound.values.toList()) drop(o, failed = false)
        val s = server
        server = null
        tx = null
        for (i in inbound.values.toList()) {
            runCatching { s?.cancelConnection(i.device) }
            unsubscribed(i.device)
        }
        runCatching { s?.close() }
        mtus.clear()
        early.clear()
        resting.clear()
        retryAfter.clear()
        failures.clear()
        if (wake.isHeld) wake.release()
    }

    /**
     * Every two seconds: give up on stuck connections, and share the radio. Scanning competes with our
     * connections for air time, so it stops during transfers and runs a quarter of the time once we are
     * connected to someone.
     */
    private fun tidy() {
        if (usable() != BluetoothState.ON || !up) return refresh()
        val t = now()
        for (o in outbound.values.toList()) {
            if (o.link == null && t - o.started > if (o.locked) 8_000 else 20_000) drop(o, failed = true)
            else if (stuck(o)) drop(o, failed = true)
        }
        for (i in inbound.values.toList()) if (stuck(i)) {
            server?.cancelConnection(i.device) // the other side connects again
            unsubscribed(i.device)
        } else if (i.looks > 1) notify(i, anyway = true) // perhaps only the callback got lost

        val busy = traffic > 20
        traffic = 0
        quiet = if (busy) 0 else quiet + 1
        for (o in outbound.values) if (o.link != null) {
            if (busy && !o.fast) speed(o, true) else if (quiet == 5 && o.fast) speed(o, false)
            if (measuring) o.gatt?.readRemoteRssi()
        }
        if (busy) wake.acquire(2 * TICK + 1000) // otherwise the phone may fall asleep in the middle of a transfer

        phase = (phase + 1) % 8
        val linked = (inbound.values + outbound.values).any { it.known }
        if (linked) aloneSince = t
        // With the screen off our timer stands still while the phone sleeps, so leave a slow scan on.
        if (busy || (linked && phase >= 2 && power.isInteractive)) scanStop() else scan()

        if (server == null) serve() else advertise()
        retryAfter.values.removeAll { it < t - 60_000 }
        if (peerOf.size > 256) peerOf.clear() // phones change their address every 15 minutes
    }

    /** For ten seconds Android has not told us to go on, or has refused the same frame again and again. */
    private fun stuck(l: Line): Boolean {
        if (l.busySince == 0L && l.held == null) { l.looks = 0; return false }
        if (++l.looks <= STUCK) return false
        stalls++
        log { "Android takes no more frames, replacing the link ($stalls so far)" }
        return true
    }

    // ---- Central role ----

    private fun scan() {
        val scanner = adapter?.bluetoothLeScanner ?: return
        val t = now()
        val mode = when {
            !power.isInteractive -> ScanSettings.SCAN_MODE_LOW_POWER
            t - aloneSince > 120_000 -> ScanSettings.SCAN_MODE_BALANCED
            else -> ScanSettings.SCAN_MODE_LOW_LATENCY
        }
        // Android ends scans after half an hour, and refuses the sixth start within 30 seconds.
        if (scanMode == mode && t - scanSince < 15 * 60_000) return
        while (scanStarts.isNotEmpty() && t - scanStarts.first() > 30_000) scanStarts.removeFirst()
        if (scanStarts.size >= 4) { postponed++; log { "search postponed, 4 starts within 30 s; ${search()}" }; return }
        scanStop()
        scanStarts += t
        starts++
        log { "search started, mode $mode; ${search()}" }
        scanSince = t
        scanMode = mode
        val filters = mutableListOf(ScanFilter.Builder().setServiceUuid(ParcelUuid(SERVICE)).build())
        LockedIPhones.BIT?.let { filters += ScanFilter.Builder().setManufacturerData(LockedIPhones.APPLE, LockedIPhones.pattern(it), LockedIPhones.mask(it)).build() }
        scanner.startScan(filters, ScanSettings.Builder().setScanMode(mode).build(), scanResults)
    }
    private fun search() = "starts $starts, postponed $postponed, results $results"
    private fun scanStop() {
        if (scanMode == null) return
        scanMode = null
        runCatching { adapter?.bluetoothLeScanner?.stopScan(scanResults) }
    }

    private val scanResults = object : ScanCallback() {
        override fun onScanResult(type: Int, r: ScanResult) {
            // The first digits of the peer's ID: the advertised name on iOS, macOS and Linux, and service
            // data on Android, where an app cannot choose the name. Only a hint to avoid double connections.
            val record = r.scanRecord
            val hint = record?.run { getServiceData(ParcelUuid(SERVICE))?.decodeToString() ?: deviceName }
            val open = record?.serviceUuids?.contains(ParcelUuid(SERVICE)) == true
            post { results++; consider(r.device, hint, locked = !open) }
        }
        override fun onScanFailed(code: Int) = post { log { "scan failed: $code" }; if (code != SCAN_FAILED_ALREADY_STARTED) scanMode = null }
    }

    private fun consider(d: BluetoothDevice, hint: String?, locked: Boolean) {
        val host = host ?: return
        val a = d.address
        if (!up || a in outbound || outbound.size >= MAX_OUTBOUND) return
        if (outbound.values.any { it.link == null }) return // connect to one device at a time: Android fails more often otherwise
        if ((retryAfter[a] ?: 0) > now() || peerOf[a]?.let(host::isLinked) == true) return
        if (only != null && hint != only) { log { "not the wanted one: $hint" }; return }
        if (hint?.length == 8 && (hint == host.localId.short || host.isLinked(hint))) return
        // Leave room for devices that certainly are ours.
        if (locked && (outbound.size >= MAX_OUTBOUND - 1 || !iPhones.mayAsk(a, now()))) return
        log { if (locked) "asking a device that may be a locked iPhone of ours" else "connecting to $hint" }
        if (locked) iPhones.asked(now())
        val o = Outbound(d)
        o.locked = locked
        outbound[a] = o
        o.gatt = d.connectGatt(context, false, Client(o), BluetoothDevice.TRANSPORT_LE)
        if (o.gatt == null) drop(o, failed = true)
    }

    private fun drop(o: Outbound, failed: Boolean, pause: Long = 1000) {
        val a = o.device.address
        if (outbound[a] !== o) return
        outbound.remove(a)
        if (o.locked && o.link == null) iPhones.notOurs(a, now())
        val n = if (failed) (failures[a] ?: 0) + 1 else 0
        failures[a] = n
        retryAfter[a] = now() + if (failed) minOf(60_000L, 1000L shl minOf(n, 6)) else pause
        runCatching { o.gatt?.disconnect() }
        runCatching { o.gatt?.close() }
        o.link?.let { host?.linkDown(it) }
    }

    private fun speed(o: Outbound, fast: Boolean) {
        o.fast = fast
        o.gatt?.requestConnectionPriority(if (fast) BluetoothGatt.CONNECTION_PRIORITY_HIGH else BluetoothGatt.CONNECTION_PRIORITY_BALANCED)
    }

    private inner class Client(val o: Outbound) : BluetoothGattCallback() {
        /** Android sends callbacks of earlier connections too; only the current one counts. */
        private fun on(f: (BluetoothGatt) -> Unit) = post { o.gatt?.takeIf { outbound[o.device.address] === o }?.let(f) }

        override fun onConnectionStateChange(g: BluetoothGatt, status: Int, state: Int) = on {
            // Status 133 stands for almost every kind of failure. The next attempt often works.
            log { "client: state $state, status $status" }
            if (status == BluetoothGatt.GATT_SUCCESS && state == BluetoothProfile.STATE_CONNECTED) {
                if (!it.requestMtu(517)) discover(it)
            } else drop(o, failed = o.link == null)
        }
        override fun onMtuChanged(g: BluetoothGatt, mtu: Int, status: Int) = on {
            if (status == BluetoothGatt.GATT_SUCCESS) { o.mtu = mtu; mtus[o.device.address] = mtu }
            if (!o.discovering) discover(it)
        }
        private fun discover(g: BluetoothGatt) { o.discovering = true; g.discoverServices() }
        override fun onServicesDiscovered(g: BluetoothGatt, status: Int) = on {
            if (o.link != null) return@on
            val s = it.getService(SERVICE)
            val rx = s?.getCharacteristic(RX)
            val tx = s?.getCharacteristic(TX)
            val enable = tx?.getDescriptor(CCCD)
            if (rx == null || tx == null || enable == null) {
                // Android may remember what this address offered before the app there was started.
                if (!o.locked) runCatching { BluetoothGatt::class.java.getMethod("refresh").invoke(it) }
                return@on drop(o, failed = true)
            }
            o.rx = rx
            it.setCharacteristicNotification(tx, true)
            val sent = if (Build.VERSION.SDK_INT >= 33) {
                it.writeDescriptor(enable, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE) == BluetoothStatusCodes.SUCCESS
            } else {
                @Suppress("DEPRECATION") run { enable.value = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE; it.writeDescriptor(enable) }
            }
            if (!sent) drop(o, failed = true)
        }
        override fun onDescriptorWrite(g: BluetoothGatt, d: BluetoothGattDescriptor, status: Int) = on {
            if (o.link != null) return@on
            if (status != BluetoothGatt.GATT_SUCCESS) return@on drop(o, failed = true)
            o.link = host?.linkUp(initiator = true, mtu = minOf(o.mtu - 3, 512))
            log { "link ${o.link} up as central, mtu ${o.mtu}, ${now() - o.started} ms" }
            if (o.link == null) return@on drop(o, failed = true)
            speed(o, true)
            it.setPreferredPhy(BluetoothDevice.PHY_LE_2M_MASK, BluetoothDevice.PHY_LE_2M_MASK, BluetoothDevice.PHY_OPTION_NO_PREFERRED)
        }
        override fun onCharacteristicChanged(g: BluetoothGatt, c: BluetoothGattCharacteristic, value: ByteArray) = receive(value)
        @Deprecated("Android 12 and older call this one")
        override fun onCharacteristicChanged(g: BluetoothGatt, c: BluetoothGattCharacteristic) {
            @Suppress("DEPRECATION") if (Build.VERSION.SDK_INT < 33) receive(c.value.copyOf())
        }
        private fun receive(value: ByteArray) { o.count.came++; on { traffic++; o.count.took(value); o.link?.let { l -> host?.received(value, l) } } }
        override fun onCharacteristicWrite(g: BluetoothGatt, c: BluetoothGattCharacteristic, status: Int) = on { o.busySince = 0; write(o) }
        override fun onReadRemoteRssi(g: BluetoothGatt, rssi: Int, status: Int) =
            on { if (status == BluetoothGatt.GATT_SUCCESS) o.link?.let { l -> host?.signal(rssi, l) } }
        override fun onServiceChanged(g: BluetoothGatt) = on {
            // The other app restarted: its service is new even if the connection survived.
            if (o.link != null) drop(o, failed = false) else it.discoverServices()
        }
    }

    private fun write(o: Outbound) {
        val link = o.link ?: return
        val rx = o.rx ?: return
        val g = o.gatt ?: return
        if (o.busySince != 0L) return
        val f = o.held ?: host?.nextFrame(link) ?: return
        val sent = if (Build.VERSION.SDK_INT >= 33) {
            g.writeCharacteristic(rx, f, BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE) == BluetoothStatusCodes.SUCCESS
        } else {
            @Suppress("DEPRECATION") run { rx.writeType = BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE; rx.value = f; g.writeCharacteristic(rx) }
        }
        if (sent) { o.sent(f); traffic++ } else { o.held = f; later { write(o) } }
    }

    // ---- Peripheral role ----

    private fun serve() {
        if (only != null) return
        val s = manager?.openGattServer(context, Server()) ?: return
        val service = BluetoothGattService(SERVICE, BluetoothGattService.SERVICE_TYPE_PRIMARY)
        service.addCharacteristic(BluetoothGattCharacteristic(RX,
            BluetoothGattCharacteristic.PROPERTY_WRITE or BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE,
            BluetoothGattCharacteristic.PERMISSION_WRITE))
        val notify = BluetoothGattCharacteristic(TX, BluetoothGattCharacteristic.PROPERTY_NOTIFY, BluetoothGattCharacteristic.PERMISSION_READ)
        notify.addDescriptor(BluetoothGattDescriptor(CCCD, BluetoothGattDescriptor.PERMISSION_READ or BluetoothGattDescriptor.PERMISSION_WRITE))
        service.addCharacteristic(notify)
        server = s
        if (!s.addService(service)) { s.close(); server = null }
    }

    private fun advertise() {
        val host = host ?: return
        if (!up || advertising || tx == null) return
        val a = adapter?.bluetoothLeAdvertiser ?: return // some older phones can only connect
        advertising = true
        a.startAdvertising(
            AdvertiseSettings.Builder().setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_BALANCED)
                .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_HIGH).setConnectable(true).build(),
            AdvertiseData.Builder().addServiceUuid(ParcelUuid(SERVICE)).build(),
            AdvertiseData.Builder().addServiceData(ParcelUuid(SERVICE), host.localId.short.encodeToByteArray()).build(),
            advertiser,
        )
    }
    private val advertiser = object : AdvertiseCallback() {
        override fun onStartFailure(code: Int) = post { log { "advertising failed: $code" }; advertising = code == ADVERTISE_FAILED_ALREADY_STARTED }
    }

    private fun subscribed(d: BluetoothDevice) {
        unsubscribed(d) // the other app restarted without losing the connection
        resting.remove(d.address)
        early[d.address] = ArrayList()
        // A link keeps its frame size, and without one it would be 20 bytes. A few devices never settle it.
        if (mtus[d.address] != null) admit(d) else later(1000) { admit(d) }
    }
    private fun admit(d: BluetoothDevice) {
        val waiting = early.remove(d.address) ?: return
        val l = host?.linkUp(initiator = false, mtu = mtus[d.address]?.let { minOf(it - 3, 512) } ?: 0)
        log { "link $l up as peripheral, mtu ${mtus[d.address]}" }
        if (l == null) { server?.cancelConnection(d); return }
        inbound[d.address] = Inbound(d, l)
        // Tell Android that we need this connection. Otherwise it ends as soon as a redundant link that we
        // opened to the same device, over the same radio connection, is closed.
        server?.connect(d, false)
        for (f in waiting) host?.received(f, l)
    }
    private fun unsubscribed(d: BluetoothDevice) { early.remove(d.address); inbound.remove(d.address)?.let { host?.linkDown(it.link) } }

    private inner class Server : BluetoothGattServerCallback() {
        override fun onServiceAdded(status: Int, s: BluetoothGattService) = post {
            if (status != BluetoothGatt.GATT_SUCCESS || server == null) return@post
            tx = s.getCharacteristic(TX)
            advertise()
        }
        override fun onConnectionStateChange(d: BluetoothDevice, status: Int, state: Int) = post {
            if (state == BluetoothProfile.STATE_DISCONNECTED) { unsubscribed(d); resting.remove(d.address); mtus.remove(d.address) }
        }
        override fun onMtuChanged(d: BluetoothDevice, mtu: Int) = post { mtus[d.address] = mtu; admit(d) }
        override fun onDescriptorReadRequest(d: BluetoothDevice, id: Int, offset: Int, desc: BluetoothGattDescriptor) = post {
            val on = d.address in inbound || d.address in early
            server?.sendResponse(d, id, BluetoothGatt.GATT_SUCCESS, offset,
                if (on) BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE else BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE)
        }
        override fun onDescriptorWriteRequest(
            d: BluetoothDevice, id: Int, desc: BluetoothGattDescriptor, prepared: Boolean, respond: Boolean, offset: Int, value: ByteArray?,
        ) = post {
            if (respond) server?.sendResponse(d, id, BluetoothGatt.GATT_SUCCESS, offset, value)
            if (value.contentEquals(BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE)) subscribed(d) else { unsubscribed(d); resting.remove(d.address) }
        }
        override fun onCharacteristicWriteRequest(
            d: BluetoothDevice, id: Int, c: BluetoothGattCharacteristic, prepared: Boolean, respond: Boolean, offset: Int, value: ByteArray?,
        ) = post {
            // Frames fit into one write; nobody needs the long form with "prepared" pieces.
            val ok = !prepared && offset == 0 && value != null
            if (respond) server?.sendResponse(d, id, if (ok) BluetoothGatt.GATT_SUCCESS else BluetoothGatt.GATT_REQUEST_NOT_SUPPORTED, offset, value)
            traffic++
            if (ok && (resting[d.address] ?: Long.MAX_VALUE) < now()) { // they still count on this link
                resting.remove(d.address)
                restored++
                log { "a link that only the other side knew is up again ($restored so far)" }
                early[d.address] = ArrayList()
                admit(d)
            }
            if (ok) inbound[d.address]?.let { it.count.came++; it.count.took(value!!); host?.received(value, it.link) } ?: early[d.address]?.let { if (it.size < 64) it += value!! }
        }
        override fun onNotificationSent(d: BluetoothDevice, status: Int) = post { inbound[d.address]?.let { it.busySince = 0; notify(it) } }
    }

    private fun notify(i: Inbound, anyway: Boolean = false) {
        val s = server ?: return
        val tx = tx ?: return
        if (i.busySince != 0L && !anyway || inbound[i.device.address] !== i) return
        val f = i.held ?: host?.nextFrame(i.link) ?: return
        val sent = if (Build.VERSION.SDK_INT >= 33) {
            s.notifyCharacteristicChanged(i.device, tx, false, f) == BluetoothStatusCodes.SUCCESS
        } else {
            @Suppress("DEPRECATION") run { tx.value = f; s.notifyCharacteristicChanged(i.device, tx, false) }
        }
        if (anyway) { if (sent) { i.held = null; i.count.sent(f) } else i.held = f } // the time goes on until Android answers
        else if (sent) { i.sent(f); traffic++ } else { i.held = f; later { notify(i) } }
    }

    // ---- Helpers ----

    /** Callbacks arrive on other threads: continue on the messenger's. */
    private fun post(f: () -> Unit) {
        try { executor.execute { if (host != null) guard(f) } } catch (_: RejectedExecutionException) {} // closed meanwhile
    }
    private fun later(ms: Long = 15, f: () -> Unit) {
        try { executor.schedule({ if (host != null) guard(f) }, ms, TimeUnit.MILLISECONDS) } catch (_: RejectedExecutionException) {}
    }
    /** The user can take a permission back, and Bluetooth can be switched off, between any two calls. */
    private fun guard(f: () -> Unit) {
        try {
            f()
        } catch (e: SecurityException) {
            log { "permission lost: ${e.message}" }
            host?.bluetooth(BluetoothState.UNAUTHORIZED)
        } catch (e: RuntimeException) { // Android throws these while its Bluetooth process restarts
            Log.w(TAG, e)
        }
    }

    companion object {
        private const val TAG = "BluetoothMessaging"
        private const val TICK = 2000L
        private const val STUCK = 5
        private const val RENEW = "technology.tiny.bluetoothmessaging.RENEW"
        private const val MAX_OUTBOUND = 5 // Android phones manage about seven connections in total
        private val SERVICE = UUID.fromString("DEEA7EB2-D4B1-4386-BFD9-FF5F948EBB5B")
        private val RX = UUID.fromString("D69CB6C8-0F90-4021-8CCB-FFE38E88DB42")
        private val TX = UUID.fromString("7081A1BA-C1A4-4695-9877-924F7222F23B")
        private val CCCD = UUID.fromString("00002902-0000-1000-8000-00805F9B34FB")
        private fun now() = SystemClock.elapsedRealtime()
        /** `adb shell setprop log.tag.BluetoothMessaging DEBUG` switches these on. */
        private inline fun log(text: () -> String) { if (Log.isLoggable(TAG, Log.DEBUG)) Log.d(TAG, text()) }

        /** What the app must ask the user for before [Messenger.start]. Android 10 and 11 tie scanning to location. */
        val permissions: List<String>
            get() = if (Build.VERSION.SDK_INT >= 31) {
                listOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT, Manifest.permission.BLUETOOTH_ADVERTISE)
            } else listOf(Manifest.permission.ACCESS_FINE_LOCATION)
    }
}
