package app.omniroute.santiago.kante

import kante.v1.Place
import org.junit.Assert.*
import org.junit.Test

class CoordinatesTest {
    @get:org.junit.Rule val identityRules = app.omniroute.santiago.kante.SharedRules.use()

    @Test
    fun swissCoordinatesAndJourneyPolylines() {
        val bern = coord(46.9488, 7.4391)
        assertEquals(469488000, bern.latE7)
        assertEquals(74391000, bern.lonE7)
        assertEquals(46.9488, bern.lat, 1e-8)
        assertEquals(7.4391, bern.lon, 1e-8)
        assertEquals(
            listOf(bern, coord(46.94671, 7.44428)),
            decodePath("_wgn~Zo|m{lCfyg@oddB"),
        )
    }

    @Test
    fun hopsUsePrecisionFive() {
        assertEquals(
            listOf(coord(38.5, -120.2), coord(40.7, -120.95), coord(43.252, -126.453)),
            decodePath("_p~iF~ps|U_ulLnnqC_mqNvxq`@", HOP_PRECISION),
        )
    }

    @Test
    fun zigZagOfALargeLongitudeDeltaDoesNotOverflow() {
        val a = coord(-89.9999999, 179.9999999)
        val b = coord(89.9999999, -179.9999999)
        assertEquals(listOf(a, b, a), decodePath("|nsrst@}~gfhjB{~gfhjBz~pmquEz~gfhjB{~pmquE"))
    }

    @Test
    fun truncatedInvalidAndOutOfBoundsLinesAreOmitted() {
        for (bad in listOf("", "???", "_wgn~Zo|m{lCfyg@odd", "!!!!", "_______", "_______?", "~~~~~~^?")) {
            assertTrue(bad, decodePath(bad).isEmpty())
        }
    }

    @Test
    fun stationIdentifiersAreSwissOnly() {
        assertEquals("8507000", uicOf("st:Parentch:1:sloid:7000"))
        assertEquals("st:Parentch:1:sloid:7000", stationIdOf("8507000"))
        assertNull(stationIdOf("8500000"))
        assertNull(stationIdOf("8700001"))
        assertNull(uicOf("st:Parentch:1:sloid:7000:1"))
        assertNull(uicOf("st:Parentfr:1:sloid:7000"))
    }

    @Test
    fun stationOriginIncludesThePlatformWalkButDestinationStopsAtTheStation() {
        val bern =
            Place.newBuilder()
                .setId("st:Parentch:1:sloid:7000")
                .setName("My private label")
                .setPos(coord(46.9487, 7.4392))
                .build()
        val start = bern.asOriginRef()
        assertEquals(bern.pos, start.pos)
        assertFalse(start.hasId())
        assertFalse(start.hasName())
        assertEquals(bern.id, bern.asRef().id)
        val onlyId = bern.toBuilder().clearPos().build().asOriginRef()
        assertEquals(bern.id, onlyId.id)
        assertFalse(onlyId.hasPos())
        assertFalse(onlyId.hasName())
    }

    @Test
    fun routingRefPreservesStationsAndNeverSendsLocalNames() {
        val position = coord(46.9488, 7.4391)
        val place = Place.newBuilder().setId("st:Parentch:1:sloid:7000").setName("Home").setPos(position)
        val station = place.build().asRef()
        assertEquals(place.id, station.id)
        assertEquals(position, station.pos)
        assertFalse(station.hasName())
        val pin = place.setId("poi:23").build().asRef()
        assertEquals(position, pin.pos)
        assertFalse(pin.hasId())
        assertFalse(pin.hasName())
        val idOnly = place.clearPos().build().asRef()
        assertEquals("poi:23", idOnly.id)
        assertFalse(idOnly.hasPos())
    }
}
