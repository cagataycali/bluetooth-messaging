package technology.tiny.mesh

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.hardware.GeomagneticField
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.hardware.display.DisplayManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Display
import android.view.Surface
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import technology.tiny.bluetoothmessaging.MeshException
import technology.tiny.bluetoothmessaging.Messenger
import technology.tiny.bluetoothmessaging.PeerId
import technology.tiny.bluetoothmessaging.Position
import kotlin.math.roundToInt

/** Shares our GPS position with the people we choose, and works out where they are. */
class Finder(private val context: Context, private val sharingChanged: () -> Unit) : SensorEventListener, LocationListener {
    /** Times are from [now]. */
    data class Theirs(val fix: Position.Fix? = null, val received: Long = 0, val signal: Int? = null, val signalAt: Long = -60_000) {
        /** Readings jump by 10 dB from one second to the next; a moving average shows the trend. */
        fun hears(s: Int) = copy(
            signal = signal?.takeIf { now() - signalAt < 15_000 }?.let { (it * 0.6 + s * 0.4).roundToInt() } ?: s, signalAt = now(),
        )
        val fresh get() = signal?.takeIf { now() - signalAt < 10_000 }
    }
    data class Direction(val distance: Double, val bearing: Double, val uncertainty: Double) {
        /** Closer than GPS can tell apart: a direction would be a guess. */
        val tooClose get() = distance <= uncertainty
    }

    var me by mutableStateOf<Location?>(null)
    /** Degrees from true north; null without a compass. */
    var heading by mutableStateOf<Float?>(null); internal set
    var poorCompass by mutableStateOf(false); private set
    val theirs = mutableStateMapOf<PeerId, Theirs>()
    /** Until when. */
    val sharing = mutableStateMapOf<PeerId, Long>()
    /** Counts up while people are being searched, so that ages on screen stay current. */
    var ticks by mutableStateOf(0); private set

    var mesh: Messenger? = null
    private val locations = context.getSystemService(LocationManager::class.java)
    private val sensors = context.getSystemService(SensorManager::class.java)
    private val display = context.getSystemService(DisplayManager::class.java).getDisplay(Display.DEFAULT_DISPLAY)
    private val main = Handler(Looper.getMainLooper())
    private var watching = false // the compass is on screen
    private var maps = 0         // maps on screen that show our position
    private var ticking = false
    private var locating = false
    private var sensing = false
    private val matrix = FloatArray(9)
    private val turned = FloatArray(9)
    private val angles = FloatArray(3)

    val allowed get() = context.granted(Manifest.permission.ACCESS_FINE_LOCATION) || context.granted(Manifest.permission.ACCESS_COARSE_LOCATION)
    val locationOff get() = !locations.isLocationEnabled
    /** Our position, if it is not older than a few minutes. */
    val fix get() = me?.takeIf { age(it) < 300 }?.let { Position.Fix(it.latitude, it.longitude, it.accuracy.toDouble(), age(it)) }
    /** Our last known position, however old. */
    val last get() = me?.let { Position.Fix(it.latitude, it.longitude, it.accuracy.toDouble(), age(it)) }

    /** The compass is visible. */
    fun watch(on: Boolean) { watching = on; update() }
    /** A map that shows our position is visible. Call it once with true and once with false. */
    fun map(on: Boolean) { maps += if (on) 1 else -1; update() }
    /** Uses a position that the phone knows already, without switching GPS on or asking for anything. */
    @SuppressLint("MissingPermission")
    fun lookUp() {
        if (!allowed) return
        for (s in locations.allProviders) try { locations.getLastKnownLocation(s)?.let(::onLocationChanged) } catch (_: SecurityException) {}
    }
    /** One measurement for the next repetition of a call for help, instead of GPS running for days. */
    @SuppressLint("MissingPermission")
    fun refreshOnce() {
        if (!allowed || locating || Build.VERSION.SDK_INT < 30) return lookUp()
        val source = if (Build.VERSION.SDK_INT >= 31 && LocationManager.FUSED_PROVIDER in locations.allProviders) LocationManager.FUSED_PROVIDER else LocationManager.GPS_PROVIDER
        try { locations.getCurrentLocation(source, null, context.mainExecutor) { l -> l?.let(::onLocationChanged) } } catch (_: RuntimeException) {} // only coarse allowed, or no such source
    }
    fun share(with: PeerId, on: Boolean) {
        if (on) sharing[with] = now() + SHARE_FOR
        else if (sharing.remove(with) != null) send(Position(stopped = true), with)
        update()
        tick()
        sharingChanged()
    }
    fun stopSharing() = sharing.keys.toList().forEach { share(it, false) }

    fun received(p: Position, from: PeerId) {
        if (p.stopped) { theirs[from]?.let { theirs[from] = it.copy(fix = null) }; return }
        var t = theirs[from] ?: Theirs()
        p.fix?.let { t = t.copy(fix = it, received = now()) }
        p.signal?.let { t = t.hears(it) }
        theirs[from] = t
    }
    fun heard(id: PeerId, rssi: Int) { theirs[id] = (theirs[id] ?: Theirs()).hears(rssi) }

    fun directionTo(id: PeerId): Direction? = theirs[id]?.fix?.let(::directionTo)
    fun directionTo(f: Position.Fix): Direction? {
        val me = me ?: return null
        val d = Position.Fix(me.latitude, me.longitude, me.accuracy.toDouble()).directionTo(f)
        return Direction(d.distance, d.bearing, me.accuracy + f.accuracy)
    }
    /** 1 to 4, or null if nothing was heard lately. */
    fun bars(id: PeerId): Int? {
        val t = theirs[id] ?: return null
        val s = t.signal?.takeIf { now() - t.signalAt < 15_000 } ?: return null
        return if (s > -55) 4 else if (s > -67) 3 else if (s > -78) 2 else 1
    }

    /** A permission was granted. */
    fun refresh() = update()
    @SuppressLint("MissingPermission")
    private fun update() {
        val wanted = watching || sharing.isNotEmpty()
        mesh?.measuresSignal = wanted
        val locate = (wanted || maps > 0) && allowed
        if (locate && !locating) {
            // "Fused" combines GPS with other sources; plain GPS also works far away from any network.
            val sources = listOfNotNull(LocationManager.GPS_PROVIDER, if (Build.VERSION.SDK_INT >= 31) LocationManager.FUSED_PROVIDER else null)
            for (s in sources) if (s in locations.allProviders) {
                try { locations.requestLocationUpdates(s, 1000, 0f, this, Looper.getMainLooper()) } catch (_: SecurityException) {} // only coarse allowed
                locations.getLastKnownLocation(s)?.takeIf { age(it) < 60 }?.let(::onLocationChanged)
            }
        } else if (!locate && locating) locations.removeUpdates(this)
        locating = locate

        if (watching && !sensing) {
            val s = sensors.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
            if (s != null) sensors.registerListener(this, s, SensorManager.SENSOR_DELAY_UI, main)
        } else if (!watching && sensing) { sensors.unregisterListener(this); heading = null }
        sensing = watching

        if (wanted && !ticking) { ticking = true; main.postDelayed(::loop, 3000) } else if (!wanted) ticking = false
    }
    private fun loop() {
        if (!ticking) return
        tick()
        main.postDelayed(::loop, 3000)
    }
    private fun tick() {
        ticks++
        for ((p, until) in sharing.toMap()) if (until < now()) share(p, false)
        val fix = me?.let { Position.Fix(it.latitude, it.longitude, it.accuracy.toDouble(), age(it)) }
        for (p in sharing.keys.toList()) send(Position(fix, theirs[p]?.fresh), p)
        // Tell people who share with us how well we hear them, without giving away where we are.
        for ((p, t) in theirs.toMap()) {
            val s = t.fresh
            if (p !in sharing && t.fix != null && s != null && now() - t.received < 30_000) send(Position(signal = s), p)
        }
    }
    private fun send(p: Position, to: PeerId) { try { mesh?.send(p, to) } catch (_: MeshException) {} } // out of range

    override fun onLocationChanged(l: Location) {
        val old = me
        if (old != null && l.elapsedRealtimeNanos < old.elapsedRealtimeNanos) return
        // Two sources report at the same time: a new but much worse position must not replace a good one.
        if (old != null && age(old) < 5 && l.accuracy > old.accuracy * 1.5f) return
        me = l
    }
    override fun onProviderDisabled(provider: String) {}
    override fun onProviderEnabled(provider: String) {}

    override fun onSensorChanged(e: SensorEvent) {
        SensorManager.getRotationMatrixFromVector(matrix, e.values)
        val (x, y) = when (display.rotation) { // the phone may be held sideways
            Surface.ROTATION_90 -> SensorManager.AXIS_Y to SensorManager.AXIS_MINUS_X
            Surface.ROTATION_180 -> SensorManager.AXIS_MINUS_X to SensorManager.AXIS_MINUS_Y
            Surface.ROTATION_270 -> SensorManager.AXIS_MINUS_Y to SensorManager.AXIS_X
            else -> SensorManager.AXIS_X to SensorManager.AXIS_Y
        }
        SensorManager.remapCoordinateSystem(matrix, x, y, turned)
        // Held upright, the direction of the top edge means nothing: use where the back of the phone points.
        if (turned[8] < 0.5f) SensorManager.remapCoordinateSystem(turned.copyOf(), SensorManager.AXIS_X, SensorManager.AXIS_Z, turned)
        SensorManager.getOrientation(turned, angles)
        // The sensor knows magnetic north; the difference to true north depends on where we are.
        val declination = me?.let { GeomagneticField(it.latitude.toFloat(), it.longitude.toFloat(), it.altitude.toFloat(), it.time).declination } ?: 0f
        val h = (Math.toDegrees(angles[0].toDouble()).toFloat() + declination + 360) % 360
        val old = heading
        // Smooth over the jump from 359 to 0 degrees.
        heading = if (old == null) h else (old + 0.3f * ((h - old + 540) % 360 - 180) + 360) % 360
    }
    override fun onAccuracyChanged(s: Sensor, accuracy: Int) { poorCompass = accuracy <= SensorManager.SENSOR_STATUS_ACCURACY_LOW }

    private fun age(l: Location) = (SystemClock.elapsedRealtimeNanos() - l.elapsedRealtimeNanos).coerceAtLeast(0) / 1e9

    companion object {
        private const val SHARE_FOR = 3_600_000L
        fun now() = SystemClock.elapsedRealtime()
    }
}

fun metres(m: Double) = when {
    m >= 950 -> "%.1f km".format(m / 1000)
    m >= 100 -> "${(m / 10).roundToInt() * 10} m"
    else -> "${m.roundToInt()} m"
}
fun compassPoint(bearing: Double) =
    listOf("north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west")[(bearing / 45).roundToInt() % 8]
