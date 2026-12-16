package app.omniroute.santiago

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LocationDemandTest {
    private fun demand(
        panel: Panel?, ready: Boolean = true, following: Boolean = false, locating: Boolean = false,
        measuring: Boolean = false, picking: Boolean = false, category: Boolean = false,
    ) = needsForegroundPosition(panel, ready, following, locating, measuring, picking, category)

    @Test fun settingsAndFormsAreIdleUnlessARealConsumerIsActive() {
        for (screen in listOf(Panel.Saved, Panel.Settings, Panel.Intro, Panel.Language, Panel.Options,
            Panel.Addons, Panel.Addon("fares"), Panel.Search(false))) {
            assertFalse(demand(screen))
            assertTrue(demand(screen, following = true))
            assertTrue(demand(screen, locating = true))
            assertTrue(demand(screen, measuring = true))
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
}
