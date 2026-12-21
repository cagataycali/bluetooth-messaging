package technology.tiny.mesh

import android.content.Context
import android.graphics.BitmapFactory
import android.os.SystemClock
import android.util.LruCache
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

/**
 * Map pictures from OpenStreetMap, the only thing this app uses the internet for. A picture that was seen
 * once stays on the phone, so it is there without a network too. Their rules: identify the app, at most two
 * requests at a time, show the attribution, keep pictures for a while, load nothing in advance.
 */
class Tiles(context: Context) {
    data class Id(val zoom: Int, val x: Int, val y: Int)

    private val folder = File(context.cacheDir, "map").apply { mkdirs() }
    private val memory = LruCache<Id, ImageBitmap>(96)
    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    private val network = Dispatchers.IO.limitedParallelism(2)
    private val failedAt = HashMap<Id, Long>() // guarded by itself

    init { CoroutineScope(SupervisorJob() + Dispatchers.IO).launch { trim() } }

    fun loaded(id: Id): ImageBitmap? = memory[id]

    /** From the phone if possible, otherwise from the internet. Null if neither works. */
    suspend fun load(id: Id): ImageBitmap? {
        memory[id]?.let { return it }
        val file = File(folder, "${id.zoom}-${id.x}-${id.y}.png")
        val known = withContext(Dispatchers.IO) { read(file) }
        if (known != null) memory.put(id, known)
        if (known != null && System.currentTimeMillis() - file.lastModified() < MONTH) return known
        val failed = synchronized(failedAt) { failedAt[id] }
        if (failed != null && SystemClock.elapsedRealtime() - failed < 30_000) return known
        val fresh = withContext(network) { if (fetch(id, file)) read(file) else null }
        if (fresh != null) memory.put(id, fresh) else synchronized(failedAt) { failedAt[id] = SystemClock.elapsedRealtime() }
        return fresh ?: known
    }
    private fun read(f: File): ImageBitmap? = if (f.exists()) BitmapFactory.decodeFile(f.path)?.asImageBitmap() else null
    private fun fetch(id: Id, to: File): Boolean {
        val c = URL(URL_PATTERN.format(id.zoom, id.x, id.y)).openConnection() as HttpURLConnection
        return try {
            c.connectTimeout = 10_000
            c.readTimeout = 10_000
            c.setRequestProperty("User-Agent", USER_AGENT)
            if (c.responseCode != 200 || c.contentLength > 1_000_000) return false
            val part = File.createTempFile("part", null, folder)
            c.inputStream.use { i -> part.outputStream().use { i.copyTo(it) } }
            part.renameTo(to)
        } catch (_: IOException) { false } finally { c.disconnect() }
    }
    /** Keeps the newest 50 MB. */
    private fun trim() {
        var total = 0L
        folder.listFiles()?.sortedByDescending { it.lastModified() }?.forEach { total += it.length(); if (total > 50_000_000) it.delete() }
    }

    companion object {
        const val URL_PATTERN = "https://tile.openstreetmap.org/%d/%d/%d.png"
        const val ATTRIBUTION = "© OpenStreetMap contributors"
        private const val USER_AGENT = "${BuildConfig.APPLICATION_ID}/${BuildConfig.VERSION_NAME} (Android)"
        private const val MONTH = 30L * 24 * 3600 * 1000
    }
}
