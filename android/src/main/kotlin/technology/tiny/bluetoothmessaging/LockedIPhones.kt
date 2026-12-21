package technology.tiny.bluetoothmessaging

/**
 * An iPhone whose app is in the background does not advertise our service UUID. It sets one of 128 bits in
 * Apple's manufacturer data instead, and every UUID in the world shares these bits. So a match may be a
 * stranger's device with another app: we ask rarely, and leave it alone once we know.
 *
 * Only used on the messenger's thread. Times are milliseconds.
 */
internal class LockedIPhones {
    private val notOurs = HashMap<String, Long>()
    private var lastAsked: Long? = null

    fun mayAsk(address: String, now: Long): Boolean {
        notOurs.values.removeAll { now - it >= FORGET }
        return address !in notOurs && lastAsked.let { it == null || now - it >= PAUSE }
    }
    fun asked(now: Long) { lastAsked = now }
    fun notOurs(address: String, now: Long) { notOurs[address] = now }

    companion object {
        const val PAUSE = 60_000L
        const val FORGET = 10 * 60_000L
        const val APPLE = 0x004C
        private const val TYPE = 0x01.toByte()

        /**
         * The bit of our service UUID, counted from the first bit that is sent. Apple does not document how it
         * is chosen, so it has to be read from our own iPhone, see LockedIPhoneTest. Null: not known, not used.
         */
        val BIT: Int? = null

        /** What [bit] looks like in Apple's manufacturer data: type 1, then 128 bits. */
        fun pattern(bit: Int) = ByteArray(17).also { it[0] = TYPE; it[1 + bit / 8] = (0x80 shr bit % 8).toByte() }
        fun mask(bit: Int) = pattern(bit).also { it[0] = -1 }
        fun bits(data: ByteArray?): List<Int> =
            if (data == null || data.size < 17 || data[0] != TYPE) emptyList() else (0 until 128).filter { data[1 + it / 8].toInt() and (0x80 shr it % 8) != 0 }
    }
}
