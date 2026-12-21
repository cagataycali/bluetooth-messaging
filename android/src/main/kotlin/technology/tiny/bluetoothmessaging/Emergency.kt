package technology.tiny.bluetoothmessaging

import java.nio.BufferUnderflowException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.text.BreakIterator
import java.util.Locale
import kotlin.math.ceil

/**
 * A call for help. It is published, so everybody in the mesh can read it, and signed, so nobody can change it.
 * Send it again and again until the person ends it; [counter] grows by one each time.
 *
 * Null means unknown everywhere.
 *
 * @param needs bits of [Need]
 * @param since Unix seconds
 * @param battery percent
 * @param next seconds until the next message, in steps of 10: who hears nothing for longer can say "silent since"
 * @param floor the basement is -1
 * @param language of the text, two letters, or empty
 * @param text at most [TEXT_MAX] bytes of UTF-8; what is longer is cut
 */
data class HelpCall(
    val kind: Kind, val counter: Int, val needs: Set<Need> = emptySet(), val people: Int? = null, val injured: Int? = null,
    val since: Long? = null, val battery: Int? = null, val next: Int = 0, val place: Position.Fix? = null, val floor: Int? = null,
    val language: String = "", val text: String = "",
) {
    /** [PRACTICE]: nobody is in danger, somebody tries out how this works. Always say so on screen. */
    enum class Kind(internal val code: Int) { CALL(1), UPDATE(2), OVER(3), PRACTICE(4), BATTERY_EMPTY(5) }
    enum class Need { HURT, TRAPPED, FIRE, WATER_OR_FOOD, MEDICINE, CANNOT_WALK, CHILD_ALONE, OTHER; internal val bit get() = 1 shl ordinal }

    fun encode(): ByteArray = write(28) {
        head(kind.code)
        byte(needs.sumOf { it.bit })
        known(people)
        known(injured)
        time(since)
        putShort(counter.toShort())
        known(battery, 100)
        byte(ceil(next / 10.0).toInt().coerceIn(0, 255))
        byte(if (place != null) 1 else 0)
        place(place)
        byte(floor?.coerceIn(-127, 127) ?: -128)
        language(language)
    } + oneLine(text, TEXT_MAX).encodeToByteArray()

    /** Whether this is newer than [other] of the same person. The counter starts again at zero after 65535. */
    fun isNewerThan(other: HelpCall) = (counter - other.counter).toShort() > 0

    /**
     * Whether this replaces what we [know] of the same person. A practice never hides or ends a real call, a
     * real call always replaces a practice, and the end of a call that nobody heard of says nothing.
     */
    fun replaces(know: HelpCall?): Boolean {
        if (know == null) return kind != Kind.OVER
        if (kind == Kind.OVER) return know.kind != Kind.OVER && since == know.since && isNewerThan(know)
        val real = kind == Kind.CALL || kind == Kind.UPDATE || kind == Kind.BATTERY_EMPTY
        if (real && know.kind == Kind.PRACTICE) return true
        if (kind == Kind.PRACTICE && know.kind != Kind.PRACTICE && know.kind != Kind.OVER) return false
        if (since != null && know.since != null && since != know.since) return since > know.since
        return isNewerThan(know)
    }

    companion object {
        const val TOPIC = "sos"
        const val TEXT_MAX = 120

        /** Null if [data] is something else. An impossible place does not make a call invalid. */
        fun decode(data: ByteArray): HelpCall? = read(data) {
            val kind = head().let { k -> Kind.entries.firstOrNull { it.code == k } } ?: return null
            val needs = byte().let { b -> Need.entries.filter { b and it.bit != 0 }.toSet() }
            val people = known()
            val injured = known()
            val since = time()
            val counter = short.toInt() and 0xffff
            val battery = known(100)
            val next = byte() * 10
            val place = place(valid = byte() and 1 != 0)
            val floor = get().toInt().takeIf { it != -128 }
            HelpCall(kind, counter, needs, people, injured, since, battery, next, place, floor, language(), text(TEXT_MAX))
        }

        /** Seconds until the next repetition, [elapsed] seconds after the call began. */
        fun pause(elapsed: Long, battery: Int?): Long = when {
            elapsed < 10 -> 10 - elapsed
            elapsed < 30 -> 30 - elapsed
            elapsed < 600 -> 60
            battery == null || battery >= 20 -> 300
            battery > 5 -> 900
            else -> 1800
        }
    }
}

/**
 * What a person says to a call for help. Never send one without a person having pressed something.
 *
 * @param counter of the call that was answered
 * @param minutes until arrival
 */
data class HelpAnswer(val kind: Kind, val caller: PeerId, val counter: Int, val minutes: Int? = null, val text: String = "") {
    enum class Kind { READ, ON_THE_WAY, ARRIVED, TOLD_EMERGENCY_SERVICES }

    fun encode(): ByteArray = write(20) {
        head(kind.ordinal + 1)
        put(caller.bytes)
        putShort(counter.toShort())
        known(minutes)
    } + oneLine(text, TEXT_MAX).encodeToByteArray()

    companion object {
        const val TOPIC = "sos/seen"
        const val TEXT_MAX = 60
        fun decode(data: ByteArray): HelpAnswer? = read(data) {
            val kind = Kind.entries.getOrNull(head() - 1) ?: return null
            val id = ByteArray(16).also(::get)
            HelpAnswer(kind, PeerId.of(id), short.toInt() and 0xffff, known(), text(TEXT_MAX))
        }
    }
}

/**
 * "I am safe", for everybody who knows the sender.
 *
 * @param time Unix seconds
 * @param practice only a trial: always say so on screen
 * @param place only if the person chose to add it
 */
data class SafeNotice(
    val kind: Kind = Kind.SAFE, val time: Long? = System.currentTimeMillis() / 1000, val battery: Int? = null, val practice: Boolean = false,
    val place: Position.Fix? = null, val language: String = "", val text: String = "",
) {
    enum class Kind { SAFE, NEEDS_SOMETHING, AT_SHELTER }

    fun encode(): ByteArray = write(21) {
        head(kind.ordinal + 1)
        time(time)
        known(battery, 100)
        byte((if (place != null) 1 else 0) or (if (practice) 2 else 0))
        place(place)
        language(language)
    } + oneLine(text, TEXT_MAX).encodeToByteArray()

    companion object {
        const val TOPIC = "safe"
        const val TEXT_MAX = 80
        fun decode(data: ByteArray): SafeNotice? = read(data) {
            val kind = Kind.entries.getOrNull(head() - 1) ?: return null
            val time = time()
            val battery = known(100)
            val flags = byte()
            val place = place(valid = flags and 1 != 0)
            SafeNotice(kind, time, battery, flags and 2 != 0, place, language(), text(TEXT_MAX))
        }
    }
}

// ---- Bytes. All numbers are little endian, the first byte is the version (1) and the kind. ----

private inline fun write(size: Int, f: ByteBuffer.() -> Unit): ByteArray = ByteBuffer.allocate(size).order(ByteOrder.LITTLE_ENDIAN).apply(f).array()
private inline fun <T> read(data: ByteArray, f: ByteBuffer.() -> T): T? =
    try { ByteBuffer.wrap(data).order(ByteOrder.LITTLE_ENDIAN).f() } catch (_: BufferUnderflowException) { null } // too short

private fun ByteBuffer.byte(b: Int) { put(b.toByte()) }
private fun ByteBuffer.byte() = get().toInt() and 0xff
private fun ByteBuffer.head(kind: Int) = byte(0x10 or kind)
/** The kind, or 0 for another version. */
private fun ByteBuffer.head() = byte().let { if (it shr 4 == 1) it and 15 else 0 }
private fun ByteBuffer.known(n: Int?, most: Int = 254) = byte(n?.coerceIn(0, most) ?: 255)
private fun ByteBuffer.known(most: Int = 254) = byte().takeIf { it <= most }
private fun ByteBuffer.time(t: Long?) { putInt((t ?: 0).coerceIn(0, 0xffffffffL).toInt()) }
private fun ByteBuffer.time() = (int.toLong() and 0xffffffffL).takeIf { it != 0L }
/** The same 12 bytes as in a shared position. */
private fun ByteBuffer.place(p: Position.Fix?) { if (p != null) put(Position(p).encode(), 2, 12) else { putLong(0); putInt(-1) } }
private fun ByteBuffer.place(valid: Boolean): Position.Fix? {
    val packet = Position(Position.Fix(0.0, 0.0, 0.0)).encode()
    get(packet, 2, 12)
    return if (valid) Position.decode(packet)?.fix else null
}
private fun ByteBuffer.language(l: String) {
    val two = l.take(2).lowercase(Locale.ROOT).takeIf { it.length == 2 && it.all { c -> c in 'a'..'z' } }
    put(two?.encodeToByteArray() ?: ByteArray(2))
}
private fun ByteBuffer.language(): String = ByteArray(2).also(::get).map { it.toInt().toChar() }.let { if (it.all { c -> c in 'a'..'z' }) it.joinToString("") else "" }
private fun ByteBuffer.text(most: Int) = oneLine(ByteArray(remaining()).also(::get).decodeToString(), most)

/** Without control characters and line breaks, and cut between characters: it is shown next to other text. */
private fun oneLine(text: String, most: Int): String =
    cut(text.map { if (it.isISOControl() || it == '\u2028' || it == '\u2029') ' ' else it }.joinToString("").trim(), most)

/** The beginning of [text] that fits into [most] bytes of UTF-8, without half characters or half emoji. */
internal fun cut(text: String, most: Int): String {
    val characters = BreakIterator.getCharacterInstance(Locale.ROOT).apply { setText(text) }
    var end = text.length
    while (text.substring(0, end).encodeToByteArray().size > most) {
        // Some BreakIterator versions split emoji on either side of a zero-width joiner.
        do { end = characters.preceding(end) }
        while (end > 0 && (text[end - 1] == '\u200d' || text[end] == '\u200d'))
    }
    return text.substring(0, end)
}
