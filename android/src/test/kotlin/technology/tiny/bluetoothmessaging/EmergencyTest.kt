package technology.tiny.bluetoothmessaging

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import technology.tiny.bluetoothmessaging.HelpCall.Kind
import technology.tiny.bluetoothmessaging.HelpCall.Need
import kotlin.random.Random

/** Fixed bytes of the help formats. The tests of the Swift library check the same bytes. */
class EmergencyTest {
    private fun bytes(s: String) = s.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
    private val time = 1_797_000_000L
    private val here = Position.Fix(48.1234567, 11.7654321, 12.0, 30.0)
    private val call = HelpCall(Kind.CALL, 7, setOf(Need.HURT, Need.TRAPPED, Need.CANNOT_WALK), 3, 1, time, 41, 60, here, -1, "de", "Keller, Treppe links. Wir klopfen.")
    private val answer = HelpAnswer(HelpAnswer.Kind.ON_THE_WAY, PeerId.parse("0".repeat(32))!!, 7, 10, "Wir kommen von der Gartenseite")
    private val safe = SafeNotice(time = time, battery = 64, language = "tr", text = "Okuldayız, Ada yanımda")

    @Test fun sameBytesAsTheOthers() {
        assertArrayEquals(bytes("11230301400b1c6b0700290601870eaf1c3143030778001e00ff64654b656c6c65722c20547265707065206c696e6b732e20576972206b6c6f7066656e2e"), call.encode())
        val read = HelpCall.decode(call.encode())!!
        assertEquals(48.1234567, read.place!!.latitude, 1e-7)
        assertEquals(11.7654321, read.place!!.longitude, 1e-7)
        assertEquals(12.0, read.place!!.accuracy, 0.11)
        assertEquals(30.0, read.place!!.age, 0.0)
        assertEquals(call, read.copy(place = here))
        assertArrayEquals(bytes("120000000000000000000000000000000007000a576972206b6f6d6d656e20766f6e206465722047617274656e7365697465"), answer.encode())
        assertEquals(answer, HelpAnswer.decode(answer.encode()))
        assertArrayEquals(bytes("11400b1c6b40000000000000000000ffffffff74724f6b756c646179c4b17a2c204164612079616ec4b16d6461"), safe.encode())
        assertEquals(safe, SafeNotice.decode(safe.encode()))
        val known = HelpAnswer(HelpAnswer.Kind.READ, PeerId.parse("0123456789abcdef0123456789abcdef")!!, 65535)
        assertEquals(known, HelpAnswer.decode(known.encode()))
    }
    @Test fun aPreviousCallCannotEndANewerOne() {
        val current = HelpCall(Kind.CALL, 2, since = 200)
        assertFalse(HelpCall(Kind.OVER, 3, since = 100).replaces(current))
        assertFalse(HelpCall(Kind.UPDATE, 3, since = 100).replaces(current))
        assertTrue(HelpCall(Kind.CALL, 1, since = 300).replaces(current))
        assertTrue(HelpCall(Kind.OVER, 3, since = 200).replaces(current))
    }
    @Test fun flagsOfSafe() {
        val trial = SafeNotice(SafeNotice.Kind.AT_SHELTER, time = null, practice = true)
        assertEquals(2, trial.encode()[6].toInt())
        assertEquals(trial, SafeNotice.decode(trial.encode()))
        assertEquals(1, safe.copy(place = here).encode()[6].toInt())
        assertEquals("unknown flags are ignored", safe, SafeNotice.decode(safe.encode().also { it[6] = 0xfc.toByte() }))
    }
    @Test fun nothingKnownAndEverythingTooBig() {
        val empty = HelpCall(Kind.PRACTICE, 65535)
        assertEquals(28, empty.encode().size)
        assertEquals(empty, HelpCall.decode(empty.encode()))
        val woman = "👩‍🚒"
        val big = HelpCall(Kind.UPDATE, 0, people = 1000, injured = -3, battery = 120, next = 99999, floor = -500, language = "english", text = woman.repeat(30)).encode()
        val cut = HelpCall.decode(big)!!
        assertTrue(big.size <= 148)
        assertEquals(listOf(254, 0, 100, -127, 2550), listOf(cut.people, cut.injured, cut.battery, cut.floor, cut.next))
        assertEquals(woman.repeat(10), cut.text)
        assertEquals("en", cut.language)
        assertEquals("ü".repeat(30), HelpAnswer.decode(answer.copy(text = "ü".repeat(99)).encode())!!.text)
        assertEquals(101, safe.copy(text = "ü".repeat(99)).encode().size)
    }
    @Test fun strangersSendAnything() {
        for (d in listOf(call.encode(), answer.encode(), safe.encode())) for (n in 0 until 20) {
            assertNull(HelpCall.decode(d.copyOf(n))); assertNull(HelpAnswer.decode(d.copyOf(n))); assertNull(SafeNotice.decode(d.copyOf(n)))
        }
        for (first in listOf(0x21, 0x10, 0x16)) assertNull(HelpCall.decode(call.encode().also { it[0] = first.toByte() }))
        assertNull(HelpAnswer.decode(answer.encode().also { it[0] = 0x15 }))
        assertNull(SafeNotice.decode(safe.encode().also { it[0] = 0x10 }))
        val wild = call.encode().also { it[13] = -1; it[14] = -1; it[15] = -1; it[16] = 127 }
        assertNotNull("no such latitude, but the call still counts", HelpCall.decode(wild))
        assertNull(HelpCall.decode(wild)!!.place)
        assertEquals("� A", HelpCall.decode(call.encode().copyOf(28) + byteArrayOf(-1, 10, 65))!!.text)
        repeat(2000) { val d = Random.nextBytes(Random.nextInt(161)); HelpCall.decode(d); HelpAnswer.decode(d); SafeNotice.decode(d) }
    }
    @Test fun repeats() {
        fun times(battery: Int?, end: Long) = generateSequence(0L) { if (it < end) it + HelpCall.pause(it, battery) else null }.toList()
        assertEquals(listOf(0L, 10, 30, 90, 150), times(80, 1300).take(5))
        assertEquals(listOf(630L, 930, 1230, 1530), times(80, 1300).takeLast(4))
        assertEquals(listOf(630L, 1530, 2430), times(19, 2000).takeLast(3))
        assertEquals(listOf(630L, 2430), times(5, 2000).takeLast(2))
        assertEquals(930L, times(null, 700).last())
    }
    @Test fun whichCallCounts() {
        fun c(k: Kind, n: Int) = HelpCall(k, n)
        assertTrue(c(Kind.CALL, 0).isNewerThan(c(Kind.CALL, 65535)))
        assertFalse(c(Kind.CALL, 3).isNewerThan(c(Kind.CALL, 3)))
        assertTrue(c(Kind.UPDATE, 5).replaces(null)) // the first one was lost on the way
        assertFalse("the end of something unknown", c(Kind.OVER, 5).replaces(null))
        assertTrue(c(Kind.OVER, 5).replaces(c(Kind.CALL, 4)))
        assertTrue(c(Kind.OVER, 5).replaces(c(Kind.PRACTICE, 4)))
        assertFalse(c(Kind.OVER, 4).replaces(c(Kind.CALL, 4)))
        for (real in listOf(Kind.CALL, Kind.UPDATE, Kind.BATTERY_EMPTY)) {
            assertFalse("a practice never hides a real call", c(Kind.PRACTICE, 9).replaces(c(real, 1)))
            assertTrue("a real call always wins", c(real, 1).replaces(c(Kind.PRACTICE, 9)))
        }
        assertTrue(c(Kind.PRACTICE, 9).replaces(c(Kind.OVER, 8)))
    }
}
