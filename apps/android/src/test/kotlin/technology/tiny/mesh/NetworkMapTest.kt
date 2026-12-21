package technology.tiny.mesh

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.PI
import kotlin.math.abs

class NetworkMapTest {
    @Test fun farDevicesSitBehindTheOneThatReachesThem() {
        val m = networkMap("me", mapOf("a" to 0, "b" to 0, "c" to 1, "d" to 2),
            mapOf("me" to listOf("a", "b"), "a" to listOf("me", "c"), "c" to listOf("a", "d"), "d" to listOf("c")))
        assertEquals(listOf("me", "a", "c", "d"), m.paths["d"])
        assertEquals(listOf("me", "b"), m.paths["b"])
        val by = m.nodes.associateBy { it.id }
        assertEquals(mapOf("a" to 1, "b" to 1, "c" to 2, "d" to 3), by.mapValues { it.value.ring })
        assertEquals(by["a"]!!.angle, by["c"]!!.angle, 1e-9)
        assertEquals(by["c"]!!.angle, by["d"]!!.angle, 1e-9)
        assertEquals(PI, abs(by["a"]!!.angle - by["b"]!!.angle), 1e-9)
        assertEquals(setOf("a" to "me", "b" to "me", "a" to "c", "c" to "d"), m.lines.toSet())
    }
    @Test fun unknownNeighboursStillAppearWithoutALine() {
        val m = networkMap("me", mapOf("a" to 0, "x" to 3), mapOf("me" to listOf("a"), "a" to listOf("me", "gone")))
        assertEquals(4, m.nodes.first { it.id == "x" }.ring)
        assertEquals(listOf("a" to "me"), m.lines)
    }
    @Test fun neverSuggestsARelayAcrossAMissingLink() {
        val m = networkMap("me", mapOf("a" to 0, "b" to 1, "c" to 2),
            mapOf("me" to listOf("a"), "b" to listOf("c")))
        assertEquals(setOf("a"), m.paths.keys)
        assertTrue("b" to "c" in m.lines)
    }
    @Test fun nobodyOverlaps() {
        val hops = (1..40).associate { "p%02d".format(it) to it % 3 }
        val m = networkMap("me", hops, emptyMap())
        assertEquals(40, m.nodes.size)
        for (ring in m.nodes.groupBy { it.ring }.values) assertEquals(ring.size, ring.map { "%.6f".format(it.angle) }.distinct().size)
        assertTrue(networkMap("me", emptyMap(), emptyMap()).nodes.isEmpty())
    }
}
