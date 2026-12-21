package technology.tiny.bluetoothmessaging

import java.nio.ByteBuffer

enum class Codec { CONTROL, OPUS, H264, TEXT }

/**
 * One packet of a live stream: voice, small video, or text as it is typed. Lost packets are not repeated,
 * because late speech is useless. See `btm_stream_packet` in `core/include/btm.h` for the payloads.
 *
 * @param stream random number chosen by the sender for each stream
 * @param seq counts packets from 0 and wraps at 65536
 * @param data at most [MAX] bytes
 */
class StreamPacket(val codec: Codec, val flags: Int, val stream: Int, val seq: Int, val data: ByteArray) {
    val isStart get() = flags and START != 0
    val isEnd get() = flags and END != 0
    val isKey get() = flags and KEY != 0
    val hasMore get() = flags and MORE != 0

    fun encode(): ByteArray = Core.streamEncode(codec.ordinal, flags, stream, seq, data) ?: throw MeshException(MeshException.TOO_BIG)

    companion object {
        const val START = 1
        /** The last packet of a stream; send it three times, with the same sequence number. */
        const val END = 2
        /** Belongs to a video key frame. */
        const val KEY = 4
        /** The video frame continues in the next packet. */
        const val MORE = 8
        const val MAX = 312

        /** Null if [data] is something else. */
        fun decode(data: ByteArray): StreamPacket? {
            val v = Core.streamDecode(data) ?: return null
            val codec = Codec.entries.getOrNull(v[0]) ?: return null
            return StreamPacket(codec, v[1], v[2], v[3], data.copyOfRange(Core.STREAM_HEADER, data.size))
        }
    }
}

/**
 * Puts the packets of one stream back in order and absorbs uneven arrival. Push packets as they arrive
 * and pop one per packet duration. [depth] packets are collected before playing starts. Not thread-safe.
 */
class JitterBuffer(depth: Int = 3) {
    sealed interface Pop {
        class Packet(val data: ByteArray) : Pop
        /** Still collecting, or ran dry: play silence and ask again. */
        data object Wait : Pop
        /** This packet is missing: conceal it. */
        data object Lost : Pop
        /** The stream has ended and everything was played. */
        data object Done : Pop
    }

    private val memory = ByteBuffer.allocateDirect(Core.jitterSize())
    private val state = IntArray(1)

    init { Core.jitterInit(memory, depth) }

    fun push(p: StreamPacket) = Core.jitterPush(memory, p.flags, p.seq, p.data)
    fun pop(): Pop {
        val data = Core.jitterPop(memory, state)
        return if (data != null) Pop.Packet(data) else when (state[0]) { -2 -> Pop.Lost; -3 -> Pop.Done; else -> Pop.Wait }
    }
}
