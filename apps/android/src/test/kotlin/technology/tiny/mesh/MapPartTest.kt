package technology.tiny.mesh

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.PI
import kotlin.math.floor
import kotlin.math.ln
import kotlin.math.sqrt

class MapPartTest {
    @Test fun positionOnTheSquareWorld() {
        assertEquals(0.5, MapPart(0.0, 0.0, 0.0).x, 1e-12)
        assertEquals(0.5, MapPart(0.0, 0.0, 0.0).y, 1e-12)
        assertEquals(0.0, MapPart(85.05, 0.0, 0.0).y, 1e-4) // the square ends here
        assertEquals((1 - ln(2 + sqrt(3.0)) / PI) / 2, MapPart(60.0, 0.0, 0.0).y, 1e-12) // Mercator's projection of 60 degrees
        assertEquals(527, floor(MapPart(60.39, 5.32, 10.0).x * 1024).toInt())
    }
    @Test fun movingThereAndBack() {
        val p = MapPart(-33.85678, 151.21530, 15.0)
        val q = p.moved(1.5, -2.0, 1.0).moved(-1.5, 2.0, 1.0)
        assertEquals(p.latitude, q.latitude, 1e-9)
        assertEquals(p.longitude, q.longitude, 1e-9)
        assertTrue(p.moved(1.0, 0.0, 1.0).longitude < p.longitude) // dragging to the right shows what is further west
        assertTrue(p.moved(0.0, 1.0, 1.0).latitude > p.latitude)
    }
    @Test fun staysOnTheWorld() {
        val p = MapPart(85.0, 179.9, 2.0).moved(-1.0, 5.0, 0.1)
        assertTrue(p.longitude in -180.0..180.0 && p.latitude < 89 && p.zoom == 2.0)
        assertEquals(19.0, MapPart(0.0, 0.0, 19.0).moved(0.0, 0.0, 4.0).zoom, 0.0)
        assertEquals(156543.0 * 256 / 1024, MapPart(0.0, 0.0, 10.0).metresPerTile, 10.0)
    }
}
