package technology.tiny.mesh

import technology.tiny.bluetoothmessaging.Codec
import technology.tiny.bluetoothmessaging.MeshException
import technology.tiny.bluetoothmessaging.StreamPacket
import java.io.ByteArrayOutputStream

/**
 * Cuts frames into packets and fits them to what the radio takes. Not thread-safe. Times are in milliseconds.
 * [send] throws [MeshException.FULL] while the queue for the radio is full.
 */
class VideoSender(val stream: Int, private val send: (StreamPacket) -> Unit) {
    var bitRate = Video.BITS; private set
    /** The next frame must be a key frame: the first one, and after something was lost. */
    var needsKey = true; private set
    private val rest = ArrayDeque<StreamPacket>()
    private var seq = 0
    private var began = 0L
    private var calmSince = -1L
    private var keyAskedAt = -1_000L

    /** The last frame is still going out: do not encode another one, and call [pump] in a moment. */
    val busy get() = rest.isNotEmpty()
    val started get() = seq > 0 || busy

    /** The other side lost a frame. Key frames are large, so not more than one every half second. */
    fun keyRequested(now: Long) {
        if (rest.firstOrNull()?.isKey == true || now - keyAskedAt <= 500) return
        keyAskedAt = now
        needsKey = true
    }
    fun add(frame: ByteArray, key: Boolean, now: Long) {
        if (busy || needsKey && !key || frame.isEmpty()) return
        if (key) needsKey = false
        if (calmSince < 0) calmSince = now
        for (from in frame.indices step StreamPacket.MAX) {
            val to = minOf(from + StreamPacket.MAX, frame.size)
            val flags = (if (seq == 0) StreamPacket.START else 0) or (if (key) StreamPacket.KEY else 0) or (if (to < frame.size) StreamPacket.MORE else 0)
            rest += StreamPacket(Codec.H264, flags, stream, seq, frame.copyOfRange(from, to))
            seq = (seq + 1) and 0xffff
        }
        began = now
        pump(now)
    }
    /**
     * A key frame is larger than the queue for the radio, so it goes out in portions. A frame that takes longer
     * than 0.3 seconds means that the picture is too rich for this connection; after one second we give it up.
     */
    fun pump(now: Long) {
        if (!busy) return
        val late = now - began
        while (busy) {
            try { send(rest.first()) } catch (e: MeshException) {
                if (e.code == MeshException.FULL && late < 1000) return
                forget()
                needsKey = true
                if (e.code == MeshException.FULL) slower(now) // otherwise the encryption is still being set up, or the person has left
                return
            }
            rest.removeFirst()
        }
        if (late > 300) slower(now)
        else if (now - calmSince >= 3000) { bitRate = minOf(Video.RATES.last, bitRate * 11 / 10); calmSince = now }
    }
    private fun slower(now: Long) { bitRate = maxOf(Video.RATES.first, bitRate * 2 / 3); calmSince = now }
    /** The numbers of packets that never went out are used again. */
    private fun forget() { rest.firstOrNull()?.let { seq = it.seq }; rest.clear() }
    /** The last packet. Send it three times. */
    fun finish(): StreamPacket { forget(); return StreamPacket(Codec.H264, StreamPacket.END, stream, seq, ByteArray(0)) }
}

/** Puts frames back together. After a loss it waits for the next key frame. Not thread-safe. */
class FrameAssembler {
    private val frame = ByteArrayOutputStream()
    private var next = -1
    /** Waiting for a key frame. */
    var needsKey = true; private set

    /** Returns a complete frame if this packet finishes one. */
    fun add(p: StreamPacket): ByteArray? {
        if (next >= 0 && (p.seq - next).toShort() < 0) return null // late or repeated
        val gap = p.seq != next
        next = (p.seq + 1) and 0xffff
        // The sender may have given up the frame before without leaving a gap, so a key frame always starts afresh.
        if (p.isKey && Video.startsKeyFrame(p.data)) { frame.reset(); needsKey = false }
        else if (gap) drop()
        if (needsKey) return null
        frame.write(p.data)
        if (frame.size() > LIMIT) drop()
        if (needsKey || p.hasMore) return null
        return frame.toByteArray().also { frame.reset() }.takeIf { it.isNotEmpty() }
    }
    /** Forgets what has come so far, also if the decoder could not use the last frame. */
    fun drop() { frame.reset(); needsKey = true }

    private companion object { const val LIMIT = 64 * 1024 }
}
