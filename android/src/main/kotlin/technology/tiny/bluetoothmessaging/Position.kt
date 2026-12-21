package technology.tiny.bluetoothmessaging

/**
 * What peers tell each other so that they can be found. Bluetooth alone gives a rough distance but no
 * direction, so the direction comes from each device's own GPS, which works without internet.
 *
 * @param signal how strongly the sender hears the receiver of this message, in dBm
 * @param stopped the sender no longer shares its position
 */
data class Position(val fix: Fix? = null, val signal: Int? = null, val stopped: Boolean = false) {
    /** [accuracy]: 68% of the time the true position is within this many metres. [age] is in seconds. */
    data class Fix(val latitude: Double, val longitude: Double, val accuracy: Double, val age: Double = 0.0) {
        fun directionTo(other: Fix): Direction =
            Core.direction(latitude, longitude, other.latitude, other.longitude).let { Direction(it[0], it[1]) }
    }
    /** [distance] in metres, [bearing] in degrees clockwise from true north. */
    data class Direction(val distance: Double, val bearing: Double)

    fun encode(): ByteArray = Core.positionEncode(doubleArrayOf(
        if (fix != null) 1.0 else 0.0, if (signal != null) 1.0 else 0.0, if (stopped) 1.0 else 0.0,
        fix?.latitude ?: 0.0, fix?.longitude ?: 0.0, fix?.accuracy ?: 0.0, (fix?.age ?: 0.0).coerceIn(0.0, 65535.0),
        (signal ?: 0).coerceIn(-128, 127).toDouble(),
    ))

    companion object {
        /** Null if [data] is something else. */
        fun decode(data: ByteArray): Position? = Core.positionDecode(data)?.let {
            Position(
                if (it[0] != 0.0) Fix(it[3], it[4], it[5], it[6]) else null,
                if (it[1] != 0.0) it[7].toInt() else null,
                it[2] != 0.0,
            )
        }
        /** Very rough distance in metres for a signal strength: walls and bodies easily change it threefold. */
        fun signalDistance(rssi: Int): Double = Core.signalDistance(rssi)
    }
}
