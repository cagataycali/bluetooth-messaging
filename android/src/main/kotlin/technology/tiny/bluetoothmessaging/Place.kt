package technology.tiny.bluetoothmessaging

import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.util.Locale
import kotlin.math.ceil

/**
 * A fixed place, shared as the text of a normal message: a `geo:` URI by RFC 5870, for example
 * `geo:41.00824,28.97836;u=8;label=Meeting%20point`. Clients that do not know it show the text.
 *
 * @param accuracy the true position is within about this many metres; null if unknown
 * @param label at most [LABEL_MAX] bytes of UTF-8
 */
data class Place(val latitude: Double, val longitude: Double, val accuracy: Double? = null, val label: String = "") {
    val fix get() = Position.Fix(latitude, longitude, accuracy ?: 0.0)
    /** "41.00824, 28.97836" */
    val coordinates get() = "${degrees(latitude)}, ${degrees(longitude)}"
    val uri: String
        get() = buildString {
            append("geo:", degrees(latitude), ",", degrees(longitude))
            accuracy?.takeIf { it >= 0 && it.isFinite() }?.let { append(";u=", ceil(it).toLong()) }
            val text = shorten(label.trim())
            if (text.isNotEmpty()) append(";label=", encode(text))
        }

    companion object {
        const val LABEL_MAX = 60
        private val NUMBER = Regex("-?[0-9]{1,3}(\\.[0-9]{1,20})?")

        /** Null unless [text] is one valid URI and nothing else. Unknown parameters are ignored. */
        fun parse(text: String): Place? {
            if (text.length > 1000 || !text.startsWith("geo:", ignoreCase = true)) return null
            val parts = text.substring(4).split(';')
            val numbers = parts[0].split(',')
            if (numbers.size !in 2..3 || !numbers.take(2).all(NUMBER::matches)) return null // a third number is the altitude
            val lat = numbers[0].toDouble()
            val lon = numbers[1].toDouble()
            if (lat !in -90.0..90.0 || lon !in -180.0..180.0) return null
            var accuracy: Double? = null
            var label = ""
            for (p in parts.drop(1)) {
                val value = p.substringAfter('=', "")
                if (p.any { it <= ' ' }) return null // a URI has no spaces: this is text that only begins like one
                when (p.substringBefore('=').lowercase(Locale.ROOT)) {
                    "crs" -> if (!value.equals("wgs84", ignoreCase = true)) return null // other coordinates mean another place
                    "u" -> accuracy = value.toDoubleOrNull()?.takeIf { it >= 0 && it.isFinite() } ?: return null
                    "label" -> label = decode(value)?.takeIf { it.encodeToByteArray().size <= LABEL_MAX } ?: return null
                }
            }
            return Place(lat, lon, accuracy, label.map { if (it.isISOControl()) ' ' else it }.joinToString("").trim())
        }

        /** Cuts a label after [LABEL_MAX] bytes, between characters. */
        fun shorten(label: String): String = cut(label, LABEL_MAX)

        /** Six decimals are 0.1 m; a last zero is left out. */
        private fun degrees(d: Double) = String.format(Locale.ROOT, "%.6f", d).removeSuffix("0").let { if (it.trim('-', '0', '.').isEmpty()) "0.00000" else it }

        private fun encode(s: String) = s.encodeToByteArray().joinToString("") {
            val c = it.toInt().toChar()
            if (c in 'a'..'z' || c in 'A'..'Z' || c in '0'..'9' || c in "-._~") "$c" else "%%%02X".format(it.toInt() and 0xff)
        }
        private fun decode(s: String): String? {
            val out = ByteBuffer.allocate(s.length * 4)
            var i = 0
            while (i < s.length) {
                if (s[i] == '%') {
                    out.put((s.drop(i + 1).take(2).takeIf { it.length == 2 }?.toIntOrNull(16)?.takeIf { it >= 0 } ?: return null).toByte())
                    i += 3
                } else {
                    val n = Character.charCount(s.codePointAt(i))
                    out.put(s.substring(i, i + n).encodeToByteArray())
                    i += n
                }
            }
            out.flip()
            return try { Charsets.UTF_8.newDecoder().decode(out).toString() } catch (_: CharacterCodingException) { null }
        }
    }
}
