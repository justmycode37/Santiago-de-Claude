package app.omniroute.santiago

import app.omniroute.santiago.kante.coord
import kante.v1.BBox
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LocationDemandTest {
    private fun demand(
        panel: Panel?, ready: Boolean = true, following: Boolean = false, locating: Boolean = false,
        measuring: Boolean = false, picking: Boolean = false, category: Boolean = false,
    ) = needsForegroundPosition(panel, ready, following, locating, measuring, picking, category)

    private fun mode(
        panel: Panel?, ready: Boolean = true, following: Boolean = false, locating: Boolean = false,
        measuring: Boolean = false, picking: Boolean = false, category: Boolean = false, lock: Boolean = false,
    ) = foregroundPositionMode(panel, ready, following, locating, measuring, picking, category, lock)

    @Test fun settingsAndFormsAreIdleUnlessARealConsumerIsActive() {
        for (screen in listOf(Panel.Saved, Panel.Settings, Panel.Intro, Panel.Language, Panel.Options,
            Panel.Addons, Panel.Addon("fares"), Panel.Search(false))) {
            assertFalse(demand(screen))
            assertEquals(PositionMode.OFF, mode(screen))
            assertTrue(demand(screen, following = true))
            assertEquals(PositionMode.HIGH_ACCURACY, mode(screen, following = true))
            assertTrue(demand(screen, locating = true))
            assertEquals(PositionMode.HIGH_ACCURACY, mode(screen, locating = true))
            assertTrue(demand(screen, measuring = true))
            assertEquals(PositionMode.HIGH_ACCURACY, mode(screen, measuring = true))
            assertTrue(demand(screen, picking = true))
        }
    }

    @Test fun sensorsStayAvailableForMapCameraAndIndoorNavigation() {
        assertFalse(demand(null, ready = false))
        assertTrue(demand(null, ready = false, following = true))
        assertTrue(demand(Panel.Search(false), category = true))
        for (screen in listOf(null, Panel.Station("bern"), Panel.Addon("ar"), Panel.Addon("mtb"),
            Panel.Nearby, Panel.Results, Panel.FollowRide, Panel.Details)) assertTrue(demand(screen))
    }

    @Test fun restingMapAndSheetsUsePassiveDotWhileActiveConsumersUseHighAccuracy() {
        for (screen in listOf(null, Panel.Results, Panel.Details, Panel.Addon("hiking"), Panel.Addon("events"))) {
            assertEquals(PositionMode.PASSIVE_DOT, mode(screen))
        }
        assertEquals(PositionMode.HIGH_ACCURACY, mode(null, lock = true))
        assertEquals(PositionMode.HIGH_ACCURACY, mode(null, following = true))
        assertEquals(PositionMode.HIGH_ACCURACY, mode(Panel.Station("bern")))
        assertEquals(PositionMode.HIGH_ACCURACY, mode(Panel.Addon("ar")))
        assertEquals(PositionMode.HIGH_ACCURACY, mode(Panel.Nearby))
        assertEquals(PositionMode.HIGH_ACCURACY, mode(Panel.Onboard))
    }

    @Test fun compassStopsWhenMarkerIsOffScreenOrAnotherSensorOwnsIt() {
        val bern = coord(46.948, 7.447)
        val bernBox = BBox.newBuilder().setSouthWest(coord(46.90, 7.40)).setNorthEast(coord(47.00, 7.50)).build()
        val zurichBox = BBox.newBuilder().setSouthWest(coord(47.34, 8.48)).setNorthEast(coord(47.42, 8.60)).build()

        // No fix yet: compass stays off.
        assertFalse(needsForegroundCompass(null, PositionMode.PASSIVE_DOT, false, null, bernBox, false, false, false))
        // Dot inside visible bounds: compass on.
        assertTrue(needsForegroundCompass(null, PositionMode.PASSIVE_DOT, true, bern, bernBox, false, false, false))
        // User panned to Zurich while dot is in Bern: compass off unless locked or face-forward.
        assertFalse(needsForegroundCompass(null, PositionMode.PASSIVE_DOT, true, bern, zurichBox, false, false, false))
        assertTrue(needsForegroundCompass(null, PositionMode.HIGH_ACCURACY, true, bern, zurichBox, true, false, false))
        assertTrue(needsForegroundCompass(null, PositionMode.PASSIVE_DOT, true, bern, zurichBox, false, true, false))
        // Station 3D, AR camera and 3D terrain do not use the map's compass listener.
        assertFalse(needsForegroundCompass(Panel.Station("bern"), PositionMode.HIGH_ACCURACY, true, bern, bernBox, true, true, false))
        assertFalse(needsForegroundCompass(Panel.Addon("ar"), PositionMode.HIGH_ACCURACY, true, bern, bernBox, true, true, false))
        assertFalse(needsForegroundCompass(null, PositionMode.PASSIVE_DOT, true, bern, bernBox, false, false, true))
    }
}
