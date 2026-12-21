package technology.tiny.mesh

import org.junit.Assert.assertEquals
import org.junit.Test

class NameTest {
    @Test fun fitsInAnAnnouncement() {
        assertEquals("🙌".repeat(8), limited("🙌".repeat(9)))
        assertEquals("a".repeat(31), limited("a".repeat(31) + "é"))
        assertEquals("Mesh", limited("Me\r\nsh"))
        assertEquals("a".repeat(32), limited("a".repeat(100_000)))
    }
}
