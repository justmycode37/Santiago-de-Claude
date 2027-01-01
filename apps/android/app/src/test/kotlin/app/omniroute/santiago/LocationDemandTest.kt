package app.omniroute.santiago

import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.coord
import kante.v1.BBox
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LocationDemandTest {
    @get:org.junit.Rule val sharedRules = app.omniroute.santiago.kante.SharedRules.use()

    private fun needsForegroundCompass(
        panel: Panel?,
        mode: PositionMode,
        hasFix: Boolean,
        point: kante.v1.Coord?,
        bounds: BBox?,
        lock: Boolean,
        forward: Boolean,
        terrain: Boolean,
        sheetCoversMap: Boolean = false,
        cameraHasSensor: Boolean = true,
    ) =
        positionSubscription(
                panel,
                mode != PositionMode.OFF,
                false,
                false,
                false,
                false,
                false,
                lock,
                hasFix,
                point,
                bounds,
                terrain,
                sheetCoversMap,
                forward,
                cameraHasSensor,
            )
            .second

    @Test
    fun unchangedDemandReusesOneAnswerOnlyWithinTheSameOwnerAndRules() {
        val rules = requireNotNull(Rules.forTests)
        val owner = LocationDemandCache()
        var calls = 0
        fun subscription(cache: LocationDemandCache, locating: Boolean = false) =
            positionSubscription(
                panel = null,
                ready = true,
                following = false,
                locating = locating,
                measuring = false,
                pickingPin = false,
                showingCategory = false,
                cache = cache,
            )

        try {
            Rules.forTests = { query ->
                calls++
                rules(query)
            }
            val first = subscription(owner)
            assertEquals(first, subscription(owner))
            assertEquals(1, calls)
            assertEquals(PositionMode.HIGH_ACCURACY_FAST, subscription(owner, locating = true).first)
            assertEquals(first, subscription(owner))
            assertEquals(3, calls)
            assertEquals(first, subscription(LocationDemandCache()))
            assertEquals(4, calls)
            Rules.forTests = { query ->
                calls++
                rules(query)
            }
            assertEquals(first, subscription(owner))
            assertEquals(5, calls)
        } finally {
            Rules.forTests = rules
        }
    }

    @Test
    fun whoGoesInAVehicleGetsGoodFixesAlsoWithTheDotOutOfSight() {
        fun mode(inVehicle: Boolean, panel: Panel? = null) =
            positionSubscription(
                    panel,
                    ready = true,
                    following = false,
                    locating = false,
                    measuring = false,
                    pickingPin = false,
                    showingCategory = false,
                    hasFix = true,
                    fixPoint = bern,
                    bounds = zurichBox,
                    inVehicle = inVehicle,
                )
                .first
        assertEquals(PositionMode.BACKGROUND_DOT, mode(false))
        assertEquals(PositionMode.HIGH_ACCURACY_AUTO, mode(true))
        assertEquals("a page without the map asks for none", PositionMode.OFF, mode(true, Panel.Settings))
    }

    private val bern = coord(46.948, 7.447)
    private val bernBox = BBox.newBuilder().setSouthWest(coord(46.90, 7.40)).setNorthEast(coord(47.00, 7.50)).build()
    private val zurichBox = BBox.newBuilder().setSouthWest(coord(47.34, 8.48)).setNorthEast(coord(47.42, 8.60)).build()

    private fun demand(
        panel: Panel?,
        ready: Boolean = true,
        following: Boolean = false,
        locating: Boolean = false,
        measuring: Boolean = false,
        picking: Boolean = false,
        category: Boolean = false,
    ) = positionSubscription(panel, ready, following, locating, measuring, picking, category).first != PositionMode.OFF

    private fun mode(
        panel: Panel?,
        ready: Boolean = true,
        following: Boolean = false,
        locating: Boolean = false,
        measuring: Boolean = false,
        picking: Boolean = false,
        category: Boolean = false,
        lock: Boolean = false,
        hasFix: Boolean = true,
        fixPoint: kante.v1.Coord? = bern,
        bounds: BBox? = bernBox,
        terrainOpen: Boolean = false,
        sheetCoversMap: Boolean = false,
    ) =
        positionSubscription(
                panel,
                ready,
                following,
                locating,
                measuring,
                picking,
                category,
                lock,
                hasFix,
                fixPoint,
                bounds,
                terrainOpen,
                sheetCoversMap,
            )
            .first

    @Test
    fun settingsAndFormsAreIdleUnlessARealConsumerIsActive() {
        for (screen in
            listOf(
                Panel.Saved,
                Panel.Explore(),
                Panel.Settings,
                Panel.Intro,
                Panel.Language,
                Panel.Options,
                Panel.Addons,
                Panel.Addon("fares"),
                Panel.Search(false),
            )) {
            assertFalse(demand(screen))
            assertEquals(PositionMode.OFF, mode(screen))
            assertTrue(demand(screen, following = true))
            assertEquals(PositionMode.HIGH_ACCURACY_FAST, mode(screen, following = true))
            assertTrue(demand(screen, locating = true))
            assertEquals(PositionMode.HIGH_ACCURACY_FAST, mode(screen, locating = true))
            assertTrue(demand(screen, measuring = true))
            assertEquals(PositionMode.HIGH_ACCURACY_FAST, mode(screen, measuring = true))
            assertTrue(demand(screen, picking = true))
            assertEquals(PositionMode.HIGH_ACCURACY_AUTO, mode(screen, picking = true))
        }
    }

    @Test
    fun sensorsStayAvailableForMapCameraAndIndoorNavigation() {
        assertEquals(PositionMode.HIGH_ACCURACY_AUTO, mode(Panel.Now, sheetCoversMap = true))
        assertFalse(demand(null, ready = false))
        assertTrue(demand(null, ready = false, following = true))
        assertTrue(demand(Panel.Search(false), category = true))
        for (screen in
            listOf(
                null,
                Panel.Station("bern"),
                Panel.Addon("ar"),
                Panel.Addon("mtb"),
                Panel.Nearby,
                Panel.Results,
                Panel.FollowRide,
                Panel.Details,
            )) assertTrue(demand(screen))
    }

    @Test
    fun visibleDotKeepsHighAccuracyWhileOffScreenOrCoveredUsesBackgroundBalanced() {
        // Home map and visible half-sheets keep HIGH_ACCURACY_AUTO (1 s moving, 5 s still).
        for (screen in listOf(null, Panel.Results, Panel.Details, Panel.Addon("hiking"), Panel.Addon("events"))) {
            assertEquals(PositionMode.HIGH_ACCURACY_AUTO, mode(screen))
        }
        // Cold start with no fix yet stays HIGH_ACCURACY_AUTO even if camera starts elsewhere.
        assertEquals(PositionMode.HIGH_ACCURACY_AUTO, mode(null, hasFix = false, fixPoint = null, bounds = zurichBox))
        // Category search, pin picking and locked camera keep HIGH_ACCURACY_AUTO even when dot is off-screen.
        assertEquals(PositionMode.HIGH_ACCURACY_AUTO, mode(Panel.Search(false), category = true, bounds = zurichBox))
        assertEquals(PositionMode.HIGH_ACCURACY_AUTO, mode(null, picking = true, bounds = zurichBox))
        assertEquals(PositionMode.HIGH_ACCURACY_AUTO, mode(null, lock = true, bounds = zurichBox))

        // Active consumers always keep 1 s HIGH_ACCURACY_FAST even when dot is off-screen or sheet covers map.
        assertEquals(PositionMode.HIGH_ACCURACY_FAST, mode(null, following = true, bounds = zurichBox))
        assertEquals(PositionMode.HIGH_ACCURACY_FAST, mode(null, locating = true, bounds = zurichBox))
        assertEquals(PositionMode.HIGH_ACCURACY_FAST, mode(Panel.Station("bern"), bounds = zurichBox))
        assertEquals(PositionMode.HIGH_ACCURACY_FAST, mode(Panel.Addon("ar"), bounds = zurichBox))
        assertEquals(PositionMode.HIGH_ACCURACY_FAST, mode(Panel.Nearby, sheetCoversMap = true))
        assertEquals(PositionMode.HIGH_ACCURACY_FAST, mode(Panel.Onboard, sheetCoversMap = true))

        // Dot off-screen, full-height sheet covering map, or 3D terrain drops to BACKGROUND_DOT (10 s BALANCED).
        assertEquals(PositionMode.BACKGROUND_DOT, mode(null, bounds = zurichBox))
        assertEquals(PositionMode.BACKGROUND_DOT, mode(Panel.Results, sheetCoversMap = true))
        assertEquals(PositionMode.BACKGROUND_DOT, mode(null, terrainOpen = true))
    }

    @Test
    fun compassStopsWhenMarkerIsOffScreenOrAnotherSensorOwnsIt() {
        // No fix yet: compass stays off.
        assertFalse(
            needsForegroundCompass(null, PositionMode.HIGH_ACCURACY_AUTO, false, null, bernBox, false, false, false),
        )
        // Dot inside visible bounds: compass on.
        assertTrue(
            needsForegroundCompass(null, PositionMode.HIGH_ACCURACY_AUTO, true, bern, bernBox, false, false, false),
        )
        // Full-height sheet covering map: compass off.
        assertFalse(
            needsForegroundCompass(
                Panel.Results,
                PositionMode.BACKGROUND_DOT,
                true,
                bern,
                bernBox,
                false,
                false,
                false,
                sheetCoversMap = true,
            ),
        )
        // User panned to Zurich while dot is in Bern: compass off unless locked or face-forward.
        assertFalse(
            needsForegroundCompass(null, PositionMode.BACKGROUND_DOT, true, bern, zurichBox, false, false, false),
        )
        assertTrue(
            needsForegroundCompass(null, PositionMode.HIGH_ACCURACY_AUTO, true, bern, zurichBox, true, false, false),
        )
        assertTrue(
            needsForegroundCompass(null, PositionMode.HIGH_ACCURACY_AUTO, true, bern, zurichBox, false, true, false),
        )
        // Station 3D, AR camera and 3D terrain do not use the map's compass listener.
        assertFalse(
            needsForegroundCompass(
                Panel.Station("bern"),
                PositionMode.HIGH_ACCURACY_FAST,
                true,
                bern,
                bernBox,
                true,
                true,
                false,
            ),
        )
        assertFalse(
            needsForegroundCompass(
                Panel.Addon("ar"),
                PositionMode.HIGH_ACCURACY_FAST,
                true,
                bern,
                bernBox,
                true,
                true,
                false,
            ),
        )
        // Unless the camera finds no sensor of its own and turns with the map's heading.
        for (panel in listOf(Panel.Station("bern"), Panel.Addon("ar"))) {
            assertTrue(
                needsForegroundCompass(
                    panel,
                    PositionMode.HIGH_ACCURACY_FAST,
                    false,
                    null,
                    bernBox,
                    false,
                    false,
                    false,
                    cameraHasSensor = false,
                ),
            )
            assertFalse(
                needsForegroundCompass(
                    panel,
                    PositionMode.OFF,
                    true,
                    bern,
                    bernBox,
                    false,
                    false,
                    false,
                    cameraHasSensor = false,
                ),
            )
        }
        assertFalse(needsForegroundCompass(null, PositionMode.BACKGROUND_DOT, true, bern, bernBox, false, false, true))
    }

    @Test
    fun onlyAFullHeightSheetInANarrowWindowHidesTheMap() {
        assertTrue(sheetHidesMap(Panel.Results, false, 412f, .92f))
        assertFalse("Half height", sheetHidesMap(Panel.Results, false, 412f, .61f))
        assertFalse("No sheet", sheetHidesMap(null, false, 412f, .92f))
        assertFalse("Beside the map", sheetHidesMap(Panel.Results, false, 840f, .92f))
        assertFalse("Guidance keeps the map", sheetHidesMap(Panel.FollowRide, false, 412f, .92f))
        assertFalse("The line explorer has its own sheet", sheetHidesMap(Panel.Results, true, 412f, .92f))
    }
}
