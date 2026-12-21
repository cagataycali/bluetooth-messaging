package technology.tiny.bluetoothmessaging

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class PlaceTest {
    @Test fun reads() {
        assertEquals(Place(41.00824, 28.97836, 8.0, "Meeting point"), Place.parse("geo:41.00824,28.97836;u=8;label=Meeting%20point"))
        assertEquals(Place(-33.85678, 151.21530), Place.parse("geo:-33.85678,151.21530"))
        assertEquals(Place(90.0, -180.0), Place.parse("geo:90,-180"))
        assertEquals(Place(1.5, 2.5, 3.5), Place.parse("GEO:1.5,2.5,100;crs=wgs84;U=3.5;unknown=x;flag"))
        assertEquals("Café 🚲", Place.parse("geo:1.00000,2.00000;label=Caf%C3%A9%20%F0%9F%9A%B2")!!.label)
    }

    @Test fun refuses() {
        for (bad in listOf(
            "geo:91,0", "geo:-90.00001,0", "geo:0,180.5", "geo:0,-181", "geo:", "geo:1", "geo:1,", "geo:1,2,3,4", "geo:NaN,1", "geo:1e1,2",
            "geo:+1,2", "geo:1,2 see you there", "see geo:1,2", "geo:1,2;u=-5", "geo:1,2;u=abc", "geo:1,2;label=%", "geo:1,2;label=%zz",
            "geo:1,2;label=%F0%9F", "geo:1,2;label=two words", "geo:1,2;crs=mars", "geo:1,2;label=" + "a".repeat(61), "", "hello",
        )) assertNull(bad, Place.parse(bad))
    }

    @Test fun writes() {
        assertEquals("geo:41.00824,28.97836;u=8;label=Meeting%20point", Place(41.00824, 28.97836, 8.0, "Meeting point").uri)
        assertEquals("geo:-33.85678,151.21530", Place(-33.85678, 151.21530).uri)
        assertEquals("geo:0.00000,0.00000;u=5", Place(-0.0000001, 0.0, 4.2).uri)
        assertEquals("geo:1.234568,-2.00000", Place(1.23456789, -2.0).uri)
        assertEquals("-33.85678, 151.21530", Place(-33.85678, 151.21530).coordinates)
    }

    @Test fun roundTripWithEmoji() {
        val p = Place(41.008243, 28.978363, 12.0, "Café 🚲; 100% = \"here\", ok?")
        assertEquals(p, Place.parse(p.uri))
    }

    @Test fun labelsAreCutBetweenCharacters() {
        val p = Place(1.0, 2.0, label = "🚲".repeat(20))
        assertEquals("🚲".repeat(15), Place.parse(p.uri)!!.label) // 60 bytes
        assert(p.uri.length <= 320)
    }
}
