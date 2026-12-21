package technology.tiny.mesh

import android.content.Context
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.media.MediaMetadataRetriever
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.net.Uri
import android.os.Build
import android.os.SystemClock
import android.provider.OpenableColumns
import android.util.LruCache
import android.util.Size
import android.webkit.MimeTypeMap
import androidx.annotation.OptIn
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.Presentation
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.Transformer
import androidx.media3.transformer.VideoEncoderSettings
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException
import kotlin.coroutines.resume
import kotlin.math.roundToInt

/** Bluetooth carries tens of kilobytes per second, so media is made small before sending. */
object Media {
    private val thumbs = LruCache<String, Bitmap>(24)

    /** Re-encoding also removes location and camera metadata. */
    suspend fun image(context: Context, source: Uri, files: Files): File? = withContext(Dispatchers.IO) {
        try {
            val b = decode(ImageDecoder.createSource(context.contentResolver, source), 1600)
            files.new("jpg").apply { outputStream().use { b.compress(Bitmap.CompressFormat.JPEG, 70, it) } }
        } catch (_: IOException) { null }
    }
    private fun decode(s: ImageDecoder.Source, side: Int) = ImageDecoder.decodeBitmap(s) { d, info, _ ->
        val scale = side.toFloat() / maxOf(info.size.width, info.size.height)
        if (scale < 1) d.setTargetSize((info.size.width * scale).roundToInt().coerceAtLeast(1), (info.size.height * scale).roundToInt().coerceAtLeast(1))
        d.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
    }
    suspend fun picture(f: File, side: Int): Bitmap? = thumbs[f.path + side] ?: withContext(Dispatchers.IO) {
        try { decode(ImageDecoder.createSource(f), side) } catch (_: IOException) { null }
    }?.also { thumbs.put(f.path + side, it) }
    suspend fun poster(f: File): Bitmap? = thumbs[f.path] ?: withContext(Dispatchers.IO) {
        val r = MediaMetadataRetriever()
        try { r.setDataSource(f.path); r.getScaledFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC, 800, 800) }
        catch (_: RuntimeException) { null } finally { r.release() }
    }?.also { thumbs.put(f.path, it) }

    /** H.264 and AAC in MP4 at medium quality: 480 lines, about 5 MB per minute. */
    @OptIn(UnstableApi::class)
    suspend fun video(context: Context, source: Uri, files: Files): File? = withContext(Dispatchers.Main) {
        val out = files.new("mp4")
        val ok = suspendCancellableCoroutine { done ->
            val size = smallHeight(context, source)?.let { listOf(Presentation.createForHeight(it)) }.orEmpty()
            val t = Transformer.Builder(context)
                .setVideoMimeType(MimeTypes.VIDEO_H264).setAudioMimeType(MimeTypes.AUDIO_AAC)
                .setEncoderFactory(DefaultEncoderFactory.Builder(context)
                    .setRequestedVideoEncoderSettings(VideoEncoderSettings.Builder().setBitrate(650_000).build()).build())
                .addListener(object : Transformer.Listener {
                    override fun onCompleted(c: Composition, r: ExportResult) { if (done.isActive) done.resume(true) }
                    override fun onError(c: Composition, r: ExportResult, e: ExportException) { if (done.isActive) done.resume(false) }
                }).build()
            val item = EditedMediaItem.Builder(MediaItem.fromUri(source)).setEffects(Effects(emptyList(), size)).build()
            // Phone cameras record HDR, which older phones and iPhones would show in washed-out colours.
            t.start(Composition.Builder(EditedMediaItemSequence(item))
                .setHdrMode(Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL).build(), out.path)
            done.invokeOnCancellation { t.cancel() }
        }
        if (ok) out else { out.delete(); null }
    }
    /** The upright height at which the short side has 480 lines, or null if the video is small already. */
    private fun smallHeight(context: Context, source: Uri): Int? {
        val r = MediaMetadataRetriever()
        return try {
            r.setDataSource(context, source)
            fun number(key: Int) = r.extractMetadata(key)?.toIntOrNull() ?: 0
            val w = number(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
            val h = number(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
            val sideways = number(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION) % 180 != 0
            val short = minOf(w, h)
            if (short <= 480) null else (480L * (if (sideways) w else h) / short).toInt() / 2 * 2
        } catch (_: RuntimeException) { 480 } finally { r.release() }
    }

    class Picked(val file: File, val name: String, val mime: String)
    /** Copies a document that the user picked, because our right to read it ends soon. */
    suspend fun copy(context: Context, source: Uri, files: Files): Picked? = withContext(Dispatchers.IO) {
        val name = context.contentResolver.query(source, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0) else null } ?: "file"
        val f = files.new(files.extensionOf(name))
        try {
            (context.contentResolver.openInputStream(source) ?: return@withContext null).use { i -> f.outputStream().use { i.copyTo(it) } }
            Picked(f, name, context.contentResolver.getType(source) ?: mimeOf(name))
        } catch (_: IOException) { f.delete(); null } catch (_: SecurityException) { f.delete(); null }
    }
    fun mimeOf(name: String) =
        MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase()) ?: "application/octet-stream"
}

/** Voice messages: AAC, 24 kbit/s, mono. */
class Recorder(private val context: Context) {
    /** When the recording began, or null. */
    var started by mutableStateOf<Long?>(null); private set
    private var rec: MediaRecorder? = null
    private var file: File? = null

    fun start(files: Files): Boolean {
        val f = files.new("m4a")
        val r = if (Build.VERSION.SDK_INT >= 31) MediaRecorder(context) else @Suppress("DEPRECATION") MediaRecorder()
        return try {
            r.setAudioSource(MediaRecorder.AudioSource.MIC)
            r.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            r.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            r.setAudioChannels(1)
            r.setAudioSamplingRate(24_000)
            r.setAudioEncodingBitRate(24_000)
            r.setOutputFile(f)
            r.prepare()
            r.start()
            rec = r
            file = f
            started = SystemClock.elapsedRealtime()
            true
        } catch (_: Exception) { r.release(); f.delete(); false } // e.g. a phone call uses the microphone
    }
    /** The recording, or null if it was discarded or too short. */
    fun finish(keep: Boolean): File? {
        val long = started?.let { SystemClock.elapsedRealtime() - it > 500 } ?: false
        started = null
        val ok = try { rec?.stop(); true } catch (_: RuntimeException) { false } // nothing was recorded
        rec?.release()
        rec = null
        val f = file
        file = null
        if (keep && long && ok) return f
        f?.delete()
        return null
    }
}

/** Plays one voice message at a time. */
object Player {
    var playing by mutableStateOf<File?>(null); private set
    private var p: MediaPlayer? = null
    fun toggle(f: File) {
        val same = playing == f
        stop()
        if (same) return
        val m = MediaPlayer()
        try {
            m.setDataSource(f.path)
            m.setOnCompletionListener { stop() }
            m.prepare()
            m.start()
            p = m
            playing = f
        } catch (_: IOException) { m.release() }
    }
    fun stop() { p?.release(); p = null; playing = null }
}
