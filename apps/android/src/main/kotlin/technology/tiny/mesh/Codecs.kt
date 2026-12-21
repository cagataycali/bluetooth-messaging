package technology.tiny.mesh

import android.graphics.ImageFormat
import android.graphics.Rect
import android.media.Image
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Surface
import java.io.Closeable
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.log10
import kotlin.math.sqrt

/** Opus at 16 kHz mono in frames of 20 ms. */
object Voice {
    const val RATE = 16_000
    const val FRAME = RATE / 50
    const val BITS = 16_000
    /** Android's decoder always answers at this rate. */
    const val OUT_RATE = 48_000
    const val OUT_FRAME = OUT_RATE / 50
    const val FRAMES_PER_PACKET = 3

    internal fun amplitude(pcm: ShortArray): Float {
        if (pcm.isEmpty()) return 0f
        val rms = sqrt(pcm.sumOf { it.toDouble() * it } / pcm.size) / 32768
        return ((20 * log10(rms.coerceAtLeast(1e-5)) + 50) / 40).toFloat().coerceIn(0f, 1f)
    }

    /** Frames of one packet, each after its length byte. */
    fun pack(frames: List<ByteArray>): ByteArray = frames.fold(ByteArray(0)) { a, f -> a + f.size.toByte() + f }
    fun unpack(d: ByteArray): List<ByteArray> = buildList {
        var i = 0
        while (i < d.size) {
            val n = d[i].toInt() and 0xff
            if (n == 0 || i + 1 + n > d.size) return@buildList
            add(d.copyOfRange(i + 1, i + 1 + n))
            i += 1 + n
        }
    }
}

class OpusEncoder : Closeable {
    private val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_OPUS)
    private val info = MediaCodec.BufferInfo()
    private var time = 0L

    init {
        val f = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_OPUS, Voice.RATE, 1)
        f.setInteger(MediaFormat.KEY_BIT_RATE, Voice.BITS)
        f.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, Voice.FRAME * 2)
        codec.configure(f, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        codec.start()
    }
    /** Takes [Voice.FRAME] samples and returns the finished frames, usually one. */
    fun encode(pcm: ShortArray): List<ByteArray> {
        val i = codec.dequeueInputBuffer(100_000)
        if (i >= 0) {
            codec.getInputBuffer(i)!!.order(ByteOrder.nativeOrder()).asShortBuffer().put(pcm)
            codec.queueInputBuffer(i, 0, pcm.size * 2, time, 0)
            time += 20_000
        }
        return codec.drain(info, 10_000) { b, flags -> if (flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0 || b.size > 255) null else b }
    }
    override fun close() { runCatching { codec.stop() }; codec.release() }
}

class OpusDecoder : Closeable {
    private val codec = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_AUDIO_OPUS)
    private val info = MediaCodec.BufferInfo()
    private var time = 0L

    init {
        fun le(size: Int, put: ByteBuffer.() -> Unit) = ByteBuffer.allocate(size).order(ByteOrder.LITTLE_ENDIAN).apply(put).also { it.flip() }
        val f = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_OPUS, Voice.OUT_RATE, 1)
        // The identification header of an Ogg Opus file: version 1, mono, nothing to skip, no gain.
        f.setByteBuffer("csd-0", le(19) { put("OpusHead".encodeToByteArray()).put(1).put(1).putShort(0).putInt(Voice.RATE).putShort(0).put(0) })
        f.setByteBuffer("csd-1", le(8) { putLong(0) })
        f.setByteBuffer("csd-2", le(8) { putLong(0) })
        codec.configure(f, null, null, 0)
        codec.start()
    }
    /** Decodes the frames of one packet. The result has [Voice.OUT_RATE] samples per second. */
    fun decode(frames: List<ByteArray>): ShortArray {
        val out = ArrayList<ByteArray>()
        for (f in frames) {
            val i = codec.dequeueInputBuffer(20_000)
            if (i < 0) continue
            codec.getInputBuffer(i)!!.put(f)
            codec.queueInputBuffer(i, 0, f.size, time, 0)
            time += 20_000
        }
        val want = frames.size * Voice.OUT_FRAME * 2
        val until = System.nanoTime() + 40_000_000
        while (out.sumOf { it.size } < want && System.nanoTime() < until) out += codec.drain(info, 5_000) { b, _ -> b }
        val all = ShortArray(out.sumOf { it.size } / 2)
        var at = 0
        for (b in out) { ByteBuffer.wrap(b).order(ByteOrder.nativeOrder()).asShortBuffer().get(all, at, b.size / 2); at += b.size / 2 }
        return all
    }
    override fun close() { runCatching { codec.stop() }; codec.release() }
}

/** Takes everything that is finished; waits at most [waitUs] for the first piece. */
private fun <T> MediaCodec.drain(info: MediaCodec.BufferInfo, waitUs: Long, take: (ByteArray, Int) -> T?): List<T> = buildList {
    var wait = waitUs
    while (true) {
        val o = dequeueOutputBuffer(info, wait)
        if (o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) continue
        if (o < 0) return@buildList
        val b = ByteArray(info.size)
        getOutputBuffer(o)!!.apply { position(info.offset) }.get(b)
        releaseOutputBuffer(o, false)
        take(b, info.flags)?.let { add(it); wait = 0 }
    }
}

/** Live video: H.264 Baseline, 240 x 320, 10 pictures per second. */
object Video {
    const val WIDTH = 240
    const val HEIGHT = 320
    const val FPS = 10
    const val BITS = 60_000
    val RATES = 24_000..120_000

    /** Where the units of an Annex B stream begin, after their start code 00 00 01. */
    fun units(b: ByteArray): List<Int> = buildList { for (i in 2 until b.size - 1) if (b[i] == 1.toByte() && b[i - 1] == 0.toByte() && b[i - 2] == 0.toByte()) add(i + 1) }
    /** A decoder can start with this piece: it begins with the parameter set of a key frame, or with the mark some encoders put before it. */
    fun startsKeyFrame(b: ByteArray): Boolean = units(b.copyOf(minOf(b.size, 8))).firstOrNull()?.let { it <= 4 && b[it].toInt() and 31 in intArrayOf(7, 9) } == true
}

class H264Encoder : Closeable {
    class Frame(val data: ByteArray, val key: Boolean)

    // At this size the software encoder is as fast, and unlike some chips it keeps to very low bit rates.
    private val codec = runCatching { MediaCodec.createByCodecName("c2.android.avc.encoder") }.getOrElse { MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC) }
    private val info = MediaCodec.BufferInfo()
    private var parameters = ByteArray(0)

    init {
        val f = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, Video.WIDTH, Video.HEIGHT)
        f.setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible)
        f.setInteger(MediaFormat.KEY_BIT_RATE, Video.BITS)
        f.setInteger(MediaFormat.KEY_BITRATE_MODE, MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_CBR)
        f.setInteger(MediaFormat.KEY_FRAME_RATE, Video.FPS)
        f.setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 4)
        f.setInteger(MediaFormat.KEY_PROFILE, MediaCodecInfo.CodecProfileLevel.AVCProfileBaseline)
        f.setInteger(MediaFormat.KEY_LEVEL, MediaCodecInfo.CodecProfileLevel.AVCLevel13)
        f.setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0)
        f.setInteger(MediaFormat.KEY_PRIORITY, 0)
        codec.configure(f, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        codec.start()
    }
    /** [fill] draws the picture into the encoder's buffer. Key frames come with their parameter sets. */
    fun encode(timeUs: Long, fill: (Image) -> Unit): List<Frame> {
        val i = codec.dequeueInputBuffer(5_000)
        if (i >= 0) {
            fill(codec.getInputImage(i)!!)
            codec.queueInputBuffer(i, 0, Video.WIDTH * Video.HEIGHT * 3 / 2, timeUs, 0)
        }
        return codec.drain(info, 30_000) { b, flags ->
            if (flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) { parameters = b; return@drain null }
            val key = flags and MediaCodec.BUFFER_FLAG_KEY_FRAME != 0
            Frame(if (key && !Video.startsKeyFrame(b)) parameters + b else b, key)
        }
    }
    fun bitRate(bits: Int) = codec.setParameters(Bundle().apply { putInt(MediaCodec.PARAMETER_KEY_VIDEO_BITRATE, bits) })
    fun keyFrame() = codec.setParameters(Bundle().apply { putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0) })
    override fun close() { runCatching { codec.stop() }; codec.release() }
}

/** Shows every picture as soon as it is decoded. The first frame must be a key frame. Call it from one thread. */
class H264Decoder(surface: Surface, private val failed: () -> Unit) : Closeable {
    private val codec = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
    private val free = ArrayDeque<Int>()
    private val waiting = ArrayDeque<ByteArray>()
    private var time = 0L
    private var closed = false
    /** Pictures shown so far. */
    @Volatile var shown = 0; private set

    init {
        codec.setCallback(object : MediaCodec.Callback() {
            override fun onInputBufferAvailable(c: MediaCodec, i: Int) = synchronized(free) { if (!closed) { free += i; feed() } }
            override fun onOutputBufferAvailable(c: MediaCodec, i: Int, info: MediaCodec.BufferInfo) =
                synchronized(free) { if (!closed) { c.releaseOutputBuffer(i, info.size > 0); shown++ } }
            override fun onError(c: MediaCodec, e: MediaCodec.CodecException) = failed()
            override fun onOutputFormatChanged(c: MediaCodec, f: MediaFormat) {}
        }, Handler(Looper.getMainLooper()))
        val f = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, Video.WIDTH, Video.HEIGHT)
        f.setInteger(MediaFormat.KEY_PRIORITY, 0)
        codec.configure(f, surface, null, 0)
        codec.start()
    }
    fun decode(frame: ByteArray) = synchronized(free) { if (!closed) { waiting += frame; feed() } }
    private fun feed() {
        while (free.isNotEmpty() && waiting.isNotEmpty()) {
            val i = free.removeFirst()
            val f = waiting.removeFirst()
            codec.getInputBuffer(i)!!.apply { clear(); if (f.size <= remaining()) put(f) }
            codec.queueInputBuffer(i, 0, f.size, time, 0)
            time += 1_000_000L / Video.FPS
        }
    }
    override fun close() = synchronized(free) { closed = true; runCatching { codec.stop() }; codec.release() }
}

/** Copies the middle of [from] into [to], scaled to fill it. Both are YUV 4:2:0 in any memory layout. */
fun copyScaled(from: Array<Plane>, crop: Rect, to: Image) {
    require(to.format == ImageFormat.YUV_420_888)
    val scale = minOf(crop.width().toFloat() / to.width, crop.height().toFloat() / to.height)
    val left = crop.left + (crop.width() - to.width * scale) / 2
    val top = crop.top + (crop.height() - to.height * scale) / 2
    for (p in 0..2) {
        val half = if (p == 0) 1 else 2
        val s = from[p]
        val d = to.planes[p]
        val columns = IntArray(to.width / half) { ((left / half + (it + 0.5f) * scale).toInt()) * s.pixelStride }
        for (y in 0 until to.height / half) {
            val row = (top / half + (y + 0.5f) * scale).toInt() * s.rowStride
            val out = y * d.rowStride
            for (x in columns.indices) d.buffer.put(out + x * d.pixelStride, s.buffer.get(row + columns[x]))
        }
    }
}
class Plane(val buffer: ByteBuffer, val rowStride: Int, val pixelStride: Int)
