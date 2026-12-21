package technology.tiny.bluetoothmessaging

import java.nio.ByteBuffer

/** The C functions of `core/include/btm.h`. `node` is the pointer from [create]; use one node from one thread only. */
internal object Core {
    init { System.loadLibrary("btm_jni") }

    const val MAX_LINKS = 12
    const val PEER_BYTES = 52
    const val STREAM_HEADER = 8

    interface Callbacks {
        fun onEvent(
            type: Int, peer: ByteArray, link: Int, transfer: Int, kind: Int, hops: Int, reason: Int, outgoing: Boolean,
            accepted: Boolean, encrypted: Boolean, urgent: Boolean, version: Int, caps: Int, size: Long, offset: Long,
            data: ByteArray, name: ByteArray, mime: ByteArray, topic: ByteArray,
        )
        fun read(transfer: Int, offset: Long, length: Int): ByteArray?
    }

    @JvmStatic external fun create(
        host: Callbacks, seed: ByteArray, name: ByteArray, caps: Int, announceMs: Int, timeoutMs: Int, autoAccept: Int,
    ): Long
    @JvmStatic external fun destroy(node: Long)
    @JvmStatic external fun setName(node: Long, name: ByteArray): Int

    @JvmStatic external fun linkUp(node: Long, link: Int, initiator: Boolean, mtu: Int): Int
    @JvmStatic external fun linkDown(node: Long, link: Int)
    @JvmStatic external fun linkReceive(node: Long, link: Int, data: ByteArray)
    @JvmStatic external fun linkNext(node: Long, link: Int): ByteArray?
    @JvmStatic external fun linkPending(node: Long, link: Int): Boolean
    @JvmStatic external fun linkPeer(node: Long, link: Int): ByteArray?
    @JvmStatic external fun tick(node: Long): Int

    @JvmStatic external fun send(node: Long, to: ByteArray, kind: Int, mime: ByteArray, name: ByteArray, size: Long, timeoutMs: Int): Long
    @JvmStatic external fun accept(node: Long, from: ByteArray, transfer: Int): Int
    @JvmStatic external fun reject(node: Long, from: ByteArray, transfer: Int): Int
    @JvmStatic external fun cancel(node: Long, peer: ByteArray, transfer: Int, outgoing: Boolean): Int
    @JvmStatic external fun datagram(node: Long, to: ByteArray, data: ByteArray, bulk: Boolean): Int
    @JvmStatic external fun publish(node: Long, topic: ByteArray, data: ByteArray, channelKey: ByteArray?, urgent: Boolean): Long
    @JvmStatic external fun subscribe(node: Long, pattern: ByteArray, on: Boolean): Int
    @JvmStatic external fun channel(node: Long, key: ByteArray, on: Boolean): Int
    @JvmStatic external fun peers(node: Long): ByteArray
    @JvmStatic external fun neighbors(node: Long, of: ByteArray?): ByteArray
    @JvmStatic external fun stats(node: Long): LongArray

    @JvmStatic external fun idFromSeed(seed: ByteArray): ByteArray
    @JvmStatic external fun positionEncode(fields: DoubleArray): ByteArray
    @JvmStatic external fun positionDecode(data: ByteArray): DoubleArray?
    @JvmStatic external fun direction(lat1: Double, lon1: Double, lat2: Double, lon2: Double): DoubleArray
    @JvmStatic external fun signalDistance(rssi: Int): Double
    @JvmStatic external fun streamEncode(codec: Int, flags: Int, stream: Int, seq: Int, data: ByteArray): ByteArray?
    @JvmStatic external fun streamDecode(data: ByteArray): IntArray?
    @JvmStatic external fun jitterSize(): Int
    @JvmStatic external fun jitterInit(memory: ByteBuffer, depth: Int)
    @JvmStatic external fun jitterPush(memory: ByteBuffer, flags: Int, seq: Int, data: ByteArray)
    @JvmStatic external fun jitterPop(memory: ByteBuffer, state: IntArray): ByteArray?
}
