package technology.tiny.bluetoothmessaging

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LockedIPhonesTest {
    @Test fun leavesStrangersAlone() {
        val l = LockedIPhones()
        assertTrue(l.mayAsk("a", 0))
        l.asked(0)
        assertFalse("one question a minute, to anybody", l.mayAsk("b", 59_999))
        assertTrue(l.mayAsk("b", 60_000))
        l.notOurs("a", 1_000)
        assertFalse(l.mayAsk("a", 600_999))
        assertTrue(l.mayAsk("a", 601_000))
    }
    @Test fun bits() {
        for (b in listOf(0, 7, 8, 127)) {
            assertEquals(listOf(b), LockedIPhones.bits(LockedIPhones.pattern(b)))
            assertEquals(-1, LockedIPhones.mask(b)[0].toInt())
        }
        assertEquals(emptyList<Int>(), LockedIPhones.bits(ByteArray(17) { -1 }.also { it[0] = 0x10 })) // another type
        assertEquals(emptyList<Int>(), LockedIPhones.bits(byteArrayOf(1, 2, 3)))
        assertEquals(emptyList<Int>(), LockedIPhones.bits(null))
    }
}
