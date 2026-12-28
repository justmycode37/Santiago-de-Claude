package app.omniroute.santiago.map

import android.content.Context
import android.view.MotionEvent
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.community.PlaceCatalog
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.search.SearchGlyphs
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.maplibre.android.maps.MapLibreMap
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** Pure JVM rules tests — zero Android runtime, zero Robolectric and zero I/O dependencies. */
class SearchPinsRulesTest {

    private fun placeLayout(
        vararg points: Float,
        selectedIndex: Int = -1,
        width: Int = 1000,
        height: Int = 1000,
        labelW: FloatArray? = null,
        labelH: FloatArray? = null,
        tilt: Double = 0.0,
        density: Float = 1f,
    ): SearchPinsPlacement {
        val n = points.size / 2
        val px = DoubleArray(points.size) { i -> points[i].toDouble() }
        val w = labelW ?: FloatArray(n)
        val h = labelH ?: FloatArray(n)
        return SearchPinsPlacement().also {
            it.place(
                n = n,
                px = px,
                labelW = w,
                labelH = h,
                selectedIndex = selectedIndex,
                tilt = tilt,
                focusY = height * 0.5f,
                width = width,
                height = height,
                density = density,
            )
        }
    }

    @Test
    fun metricsAndThemeTokensMatchWebPlacePinSpec() {
        assertEquals(28f, SearchPinsMetrics.DISC_DP, 0f)
        assertEquals(11.5f, SearchPinsMetrics.TITLE_SIZE_DP, 0f)
        assertEquals(120f, SearchPinsMetrics.TITLE_MAX_WIDTH_DP, 0f)
        assertEquals(1.25f, SearchPinsMetrics.SELECTED_SCALE, 0f)
        assertEquals(0.9f, SearchPinsMetrics.PRESSED_SCALE, 0f)

        val light = searchPinsThemeColors(dark = false, satellite = false)
        assertEquals(0xFFFFFFFF.toInt(), light.discBorderArgb)
        assertEquals(0xFF1C1C1E.toInt(), light.labelInkArgb)
        assertEquals(0xFFFFFFFF.toInt(), light.labelHaloArgb)

        val dark = searchPinsThemeColors(dark = true, satellite = false)
        assertEquals(0xFF1C1C1E.toInt(), dark.discBorderArgb)
        assertEquals(0xFFFFFFFF.toInt(), dark.labelInkArgb)
        assertEquals(0xFF000000.toInt(), dark.labelHaloArgb)

        val lightSatellite = searchPinsThemeColors(dark = false, satellite = true)
        assertEquals(0xFFFFFFFF.toInt(), lightSatellite.discBorderArgb)
        assertEquals(0xFFFFFFFF.toInt(), lightSatellite.labelInkArgb)
        assertEquals(0xFF000000.toInt(), lightSatellite.labelHaloArgb)

        val darkSatellite = searchPinsThemeColors(dark = true, satellite = true)
        assertEquals(0xFF1C1C1E.toInt(), darkSatellite.discBorderArgb)
        assertEquals(0xFFFFFFFF.toInt(), darkSatellite.labelInkArgb)
        assertEquals(0xFF000000.toInt(), darkSatellite.labelHaloArgb)

        assertEquals(1f, SearchPinsMetrics.perspective(500f, 500f, 1000, 0.0), 0f)
        assertTrue(SearchPinsMetrics.perspective(900f, 500f, 1000, 60.0) > 1f)
        assertTrue(SearchPinsMetrics.perspective(100f, 500f, 1000, 60.0) < 1f)
    }

    @Test
    fun badgesMatchNativeSearchPaletteAndLiftNavyInDarkMode() {
        val toilet =
            Place.newBuilder()
                .setId("poi:1")
                .setName("Toilets")
                .setCategory("Toilets")
                .setIcon("toilets")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setPos(coord(46.95, 7.44))
                .build()
        val lightToilet = searchPinBadge(toilet, dark = false)
        val darkToilet = searchPinBadge(toilet, dark = true)
        assertEquals(0xFF344D77L, lightToilet.fill)
        assertEquals(0xFF4A6AA3L, darkToilet.fill)
        assertEquals(SearchGlyphs.TOILET, lightToilet.path)
        assertNotEquals(
            searchPinSpriteKey(lightToilet, dark = false),
            searchPinSpriteKey(darkToilet, dark = true),
        )

        val bundledWc =
            Place.newBuilder()
                .setId("pl:toilets:7440000:46950000")
                .setName("Public toilet")
                .setCategory("Public toilet")
                .setIcon("wc")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setPos(coord(46.95, 7.44))
                .build()
        assertEquals(PlaceCatalog.glyphs.getValue("wc"), searchPinBadge(bundledWc, dark = false).path)

        val cafe =
            Place.newBuilder()
                .setId("poi:2")
                .setName("Adriano's")
                .setCategory("Café")
                .setIcon("cafe")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setPos(coord(46.95, 7.44))
                .build()
        val cafeBadge = searchPinBadge(cafe, dark = false)
        assertEquals(0xFFFF7241L, cafeBadge.fill)
        assertEquals(SearchGlyphs.CAFE, cafeBadge.path)

        val tramStop =
            Place.newBuilder()
                .setId("st:8507000")
                .setName("Bern")
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .addModes(Mode.MODE_TRAM)
                .setPos(coord(46.95, 7.44))
                .build()
        assertEquals(SearchGlyphs.TRAM, searchPinBadge(tramStop, dark = false).path)
    }

    @Test
    fun titlesLocalizeUnnamedFallbackKindsWithoutAlteringProperNamesAndStaySingleLine() {
        val unnamedWc =
            Place.newBuilder()
                .setId("poi:wc1")
                .setName("Toilets")
                .setCategory("Toilets")
                .setIcon("toilets")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setPos(coord(46.95, 7.44))
                .build()
        assertEquals("Toilettes", searchPinTitle(unnamedWc, "fr"))
        assertEquals("Toiletten", searchPinTitle(unnamedWc, "de-CH"))
        assertEquals("Servizi igienici", searchPinTitle(unnamedWc, "it"))
        assertEquals("Toilets", searchPinTitle(unnamedWc, "en"))

        val operatorWc =
            Place.newBuilder()
                .setId("poi:wc2")
                .setName("Toilets (Stadt Bern)")
                .setCategory("Toilets")
                .setIcon("toilets")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setPos(coord(46.95, 7.44))
                .build()
        assertEquals("Toilettes (Stadt Bern)", searchPinTitle(operatorWc, "fr"))

        val bareIconWc =
            Place.newBuilder()
                .setId("poi:wc3")
                .setName("Toilets")
                .setIcon("toilets")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setPos(coord(46.95, 7.44))
                .build()
        assertEquals("Toilettes", searchPinTitle(bareIconWc, "fr"))

        val parkRestaurant =
            Place.newBuilder()
                .setId("poi:r1")
                .setName("Park")
                .setCategory("Restaurant")
                .setIcon("restaurant")
                .setDetail("Restaurant · Seestrasse 2")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setPos(coord(46.95, 7.44))
                .build()
        assertEquals("Park", searchPinTitle(parkRestaurant, "fr"))

        val multiline =
            Place.newBuilder()
                .setId("poi:n1")
                .setName("  Nette\n\tToilette   Bern  ")
                .setCategory("Toilets")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setPos(coord(46.95, 7.44))
                .build()
        assertEquals("Nette Toilette Bern", searchPinTitle(multiline, "fr"))
    }

    @Test
    fun overlappingIconsDeclutterByEarlierIndexAndYieldToSelectedItem() {
        // Probe 11 case: pins 1 and 4 are ~8 px apart, pin 3 is 38 px below.
        val unselected = placeLayout(500f, 300f, 508f, 303f, 500f, 338f)
        assertTrue(unselected.visible[0])
        assertFalse(unselected.placed[1])
        assertTrue(unselected.visible[2])
        assertEquals(0, unselected.hit(508f, 303f, 0f))

        // Selecting overlapping pin #1 flips priority: #1 pops to 1.25x on top and suppresses #0.
        val withSecondSelected =
            placeLayout(
                500f,
                300f,
                508f,
                303f,
                500f,
                338f,
                selectedIndex = 1,
            )
        assertFalse(withSecondSelected.placed[0])
        assertTrue(withSecondSelected.visible[1])
        assertTrue(withSecondSelected.visible[2])
        assertEquals(1, withSecondSelected.hit(504f, 302f, 0f))
        assertEquals(1, withSecondSelected.drawOrder[withSecondSelected.drawCount - 1])
    }

    @Test
    fun wideLabelsNeverHideNearbyIconsAndCollidingLabelsDeclutterCleanly() {
        val w = floatArrayOf(115f, 95f)
        val h = floatArrayOf(14f, 14f)
        // Pin 1 sits 30 px directly below Pin 0: Pin 0's bottom label (y=316..330) would draw over
        // Pin 1's 28px disc (y=316..344). Both discs stay visible & tappable; Pin 0's label drops!
        val vertical = placeLayout(500f, 300f, 500f, 330f, labelW = w, labelH = h)
        assertTrue(vertical.visible[0])
        assertTrue(vertical.visible[1])
        assertFalse(vertical.labeled[0])
        assertTrue(vertical.labeled[1])
        assertEquals(0, vertical.hit(500f, 300f, 0f))
        assertEquals(1, vertical.hit(500f, 330f, 0f))

        // Side-by-side nearby pins (40 px apart horizontally) with wide 100 px labels:
        // both discs show and remain tappable; earlier pin keeps its label, later label yields.
        val sideBySide = placeLayout(480f, 400f, 520f, 400f, labelW = floatArrayOf(100f, 100f), labelH = h)
        assertTrue(sideBySide.visible[0])
        assertTrue(sideBySide.visible[1])
        assertTrue(sideBySide.labeled[0])
        assertFalse(sideBySide.labeled[1])
    }

    @Test
    fun nearbyPinsStayTappableWhileTiesFavorSelectedThenEarlierItems() {
        // Two nearby pins 26 px apart (centres at 500 and 526, disc radius 14 px).
        val p = placeLayout(500f, 500f, 526f, 500f)
        assertTrue(p.visible[0] && p.visible[1])
        // Direct tap on Pin 1 wins even with large padding that also covers Pin 0.
        assertEquals(1, p.hit(524f, 500f, 18f))
        assertEquals(0, p.hit(502f, 500f, 18f))
        // Equidistant tie (x = 513) favors earlier item (0).
        assertEquals(0, p.hit(513f, 500f, 12f))

        // When Pin 1 is selected (1.25x radius = 17.5 px), Pin 0 at 26 px stays visible & tappable!
        val sel = placeLayout(500f, 500f, 526f, 500f, selectedIndex = 1)
        assertTrue(sel.visible[0] && sel.visible[1])
        // Direct tap inside Pin 1's 1.25x disc (526 - 17.5 = 508.5..543.5) hits selected Pin 1.
        assertEquals(1, sel.hit(512f, 500f, 12f))
        // Direct tap on Pin 0's uncovered left side (x = 496) still hits nearby Pin 0!
        assertEquals(0, sel.hit(496f, 500f, 12f))
    }

    @Test
    fun hitRespectsRoundDiscGeometryShownLabelsAndEdgeCulling() {
        val p =
            placeLayout(
                500f,
                500f,
                -25f,
                800f, // placed inside 100px margin, completely off-screen -> not visible or hittable
                labelW = floatArrayOf(80f, 0f),
                labelH = floatArrayOf(14f, 0f),
            )
        assertEquals(0, p.hit(513.5f, 500f, 0f))
        assertEquals(-1, p.hit(510.5f, 510.5f, 0f)) // outside 14px circle, inside bounding square
        assertEquals(-1, p.hit(516f, 500f, 0f))
        assertEquals(0, p.hit(516f, 500f, 3f))
        // Shown label below disc (top = 500 + 14 + 2 = 516..530, x = 460..540) is hittable.
        assertEquals(0, p.hit(535f, 522f, 0f))
        assertEquals(-1, p.hit(548f, 522f, 0f))
        // Off-screen margin pin is placed for collision stability, never hittable.
        assertTrue(p.placed[1])
        assertFalse(p.visible[1])
        assertEquals(-1, p.hit(-25f, 800f, 40f))
    }

    @Test
    fun springPopsTo125AndHonoursReducedMotionAndPressScale() {
        val spring = SearchPinSpring()
        spring.onSelectionChanged(nextSelected = 2, nowMs = 1000L, reducedMotion = false)
        assertTrue(spring.isAnimating(1050L, reducedMotion = false))
        assertEquals(1f, spring.discScale(2, 1000L, reducedMotion = false), 1e-3f)
        // Overshoots slightly past 1.25 mid-flight, then settles to exact 1.25.
        assertTrue(spring.discScale(2, 1125L, reducedMotion = false) > 1.25f)
        assertEquals(
            1.25f,
            spring.discScale(2, 1000L + SearchPinsMetrics.POP_DURATION_MS, reducedMotion = false),
            1e-4f,
        )
        assertFalse(spring.isAnimating(1000L + SearchPinsMetrics.POP_DURATION_MS, reducedMotion = false))

        // Press feedback scales by 0.9x.
        spring.onPressChanged(nextPressed = 2, nowMs = 2000L, reducedMotion = false)
        assertEquals(
            1.25f * 0.9f,
            spring.discScale(2, 2000L + SearchPinsMetrics.PRESS_DURATION_MS, reducedMotion = false),
            1e-4f,
        )

        // Reduced motion snaps immediately with zero animation frames.
        val reduced = SearchPinSpring()
        reduced.onSelectionChanged(nextSelected = 0, nowMs = 500L, reducedMotion = true)
        assertFalse(reduced.isAnimating(500L, reducedMotion = true))
        assertEquals(1.25f, reduced.discScale(0, 500L, reducedMotion = true), 0f)
        reduced.onPressChanged(nextPressed = 0, nowMs = 500L, reducedMotion = true)
        assertFalse(reduced.isAnimating(500L, reducedMotion = true))
        assertEquals(1.25f * 0.9f, reduced.discScale(0, 500L, reducedMotion = true), 1e-5f)
    }

    private fun placeWith(
        vararg points: Float,
        selectedIndex: Int = -1,
        labelW: FloatArray,
        generic: BooleanArray? = null,
        labelTier: ByteArray? = null,
        groups: IntArray? = null,
        insetBottom: Float = 0f,
        avoidCredits: Boolean = true,
        twoLineCredits: Boolean = false,
        rtl: Boolean = false,
        creditWidthPx: Int = 0,
        creditHeightPx: Int = 0,
        width: Int = 1000,
        height: Int = 1000,
    ): SearchPinsPlacement {
        val n = points.size / 2
        return SearchPinsPlacement().also {
            it.place(
                n = n,
                px = DoubleArray(points.size) { i -> points[i].toDouble() },
                labelW = labelW,
                labelH = FloatArray(n) { 14f },
                selectedIndex = selectedIndex,
                tilt = 0.0,
                focusY = height * 0.5f,
                width = width,
                height = height,
                density = 1f,
                groups = groups,
                generic = generic,
                insetBottom = insetBottom,
                labelTier = labelTier,
                avoidCredits = avoidCredits,
                twoLineCredits = twoLineCredits,
                rtl = rtl,
                creditWidthPx = creditWidthPx,
                creditHeightPx = creditHeightPx,
            )
        }
    }

    @Test
    fun genericTitlesAreDetectedWithoutTouchingProperNamesOrOperatorForms() {
        fun poi(name: String, category: String = "", icon: String = "") =
            Place.newBuilder()
                .setId("poi:g")
                .setName(name)
                .setCategory(category)
                .setIcon(icon)
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setPos(coord(46.95, 7.44))
                .build()

        assertTrue(searchPinTitleIsGeneric(poi("Toilets", category = "Toilets", icon = "toilets")))
        assertTrue(searchPinTitleIsGeneric(poi("Toilets", icon = "toilets")))
        assertTrue(searchPinTitleIsGeneric(poi("Toilettes", category = "Toilets")))
        assertTrue(searchPinTitleIsGeneric(poi("", category = "Toilets")))
        assertFalse(searchPinTitleIsGeneric(poi("Toilets (Stadt Bern)", category = "Toilets")))
        assertFalse(searchPinTitleIsGeneric(poi("Hygienecenter", category = "Toilets", icon = "toilets")))
        assertFalse(searchPinTitleIsGeneric(poi("Park", category = "Restaurant", icon = "restaurant")))
        val station =
            Place.newBuilder()
                .setId("st:1")
                .setName("Bern")
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .setPos(coord(46.95, 7.44))
                .build()
        assertFalse(searchPinTitleIsGeneric(station))
    }

    @Test
    fun genericCaptionsHideOnCrowdedIdenticalIconsButStayOnSparseMaps() {
        val w = floatArrayOf(60f, 60f, 60f)
        val generic = booleanArrayOf(true, true, true)
        // Three identical generic pins in view: the icon already says it, no repeated captions.
        val crowded =
            placeWith(200f, 300f, 500f, 300f, 800f, 300f, labelW = w, generic = generic, groups = intArrayOf(0, 0, 0))
        assertTrue(crowded.visible[0] && crowded.visible[1] && crowded.visible[2])
        assertFalse(crowded.labeled[0] || crowded.labeled[1] || crowded.labeled[2])

        // Two identical pins (sparse / zoomed in): captions are helpful and stay.
        val sparse =
            placeWith(
                200f,
                300f,
                500f,
                300f,
                labelW = w,
                generic = booleanArrayOf(true, true),
                groups = intArrayOf(0, 0),
            )
        assertTrue(sparse.labeled[0] && sparse.labeled[1])

        // Same count but different icons never counts as repeated.
        val mixed =
            placeWith(200f, 300f, 500f, 300f, 800f, 300f, labelW = w, generic = generic, groups = intArrayOf(0, 1, 2))
        assertTrue(mixed.labeled[0] && mixed.labeled[1] && mixed.labeled[2])

        // Selected and proper-named pins keep their captions inside a crowd.
        val named =
            placeWith(
                200f,
                300f,
                500f,
                300f,
                800f,
                300f,
                selectedIndex = 0,
                labelW = w,
                generic = booleanArrayOf(true, false, true),
                groups = intArrayOf(0, 0, 0),
            )
        assertTrue(named.labeled[0])
        assertTrue(named.labeled[1])
        assertFalse(named.labeled[2])
    }

    @Test
    fun properNamesWinLabelSpaceOverEarlierGenericCaptions() {
        // Pins 30 px apart with 100 px captions: only one caption fits. The earlier pin is generic.
        val p =
            placeWith(
                500f,
                400f,
                530f,
                400f,
                labelW = floatArrayOf(100f, 100f),
                generic = booleanArrayOf(true, false),
                groups = intArrayOf(0, 0),
            )
        assertTrue(p.visible[0] && p.visible[1])
        assertFalse(p.labeled[0])
        assertTrue(p.labeled[1])
    }

    @Test
    fun labelsAreNeverSplitByViewportEdgesAndSelectedStaysDiscoverable() {
        val w = floatArrayOf(100f)
        // Named pin 30 px from the left edge slides right (disc stays under the label) so it is whole.
        val shifted = placeWith(30f, 500f, labelW = w)
        assertTrue(shifted.labeled[0])
        assertEquals(24f, shifted.labelDx[0], 1e-3f)

        // Too close to the edge to slide without detaching from its disc: caption dropped, disc stays.
        val detached = placeWith(10f, 500f, labelW = w)
        assertTrue(detached.visible[0])
        assertFalse(detached.labeled[0])

        // Generic captions never slide: dropped instead of showing off-centre.
        val genericEdge = placeWith(30f, 500f, labelW = w, generic = booleanArrayOf(true), groups = intArrayOf(0))
        assertFalse(genericEdge.labeled[0])

        // Selected clamps even at the extreme edge and is hit through its shifted label.
        val sel = placeWith(10f, 500f, selectedIndex = 0, labelW = w)
        assertTrue(sel.labeled[0])
        assertEquals(44f, sel.labelDx[0], 1e-3f)
        assertEquals(0, sel.hit(50f, 526f, 0f))
        assertEquals(-1, sel.hit(110f, 526f, 0f))

        // Right edge mirrors the left edge.
        val right = placeWith(970f, 500f, labelW = w)
        assertTrue(right.labeled[0])
        assertEquals(-24f, right.labelDx[0], 1e-3f)
    }

    @Test
    fun labelsFlipAboveWhenTheBottomEdgeOrSheetWouldCutThem() {
        val w = floatArrayOf(80f)
        val nearBottom = placeWith(500f, 990f, labelW = w)
        assertTrue(nearBottom.labeled[0])
        assertEquals(960f, nearBottom.labelTop[0], 1e-3f) // 990 - 14 (disc) - 2 (gap) - 14 (text)

        val selected = placeWith(500f, 990f, selectedIndex = 0, labelW = w)
        assertTrue(selected.labeled[0])
        assertEquals(956.5f, selected.labelTop[0], 1e-3f) // 17.5 selected radius

        // A 200 px sheet inset makes the visible rect end at 796 (minus the 4 px edge margin).
        val sheet = placeWith(500f, 780f, labelW = w, insetBottom = 200f)
        assertTrue(sheet.labeled[0])
        assertEquals(750f, sheet.labelTop[0], 1e-3f)
        val clear = placeWith(500f, 700f, labelW = w, insetBottom = 200f)
        assertEquals(716f, clear.labelTop[0], 1e-3f)
    }

    @Test
    fun captionsUseOperatorOnlyForGeneratedCategoryOperatorFormsAndPreserveActualNames() {
        fun poi(name: String, category: String = "", icon: String = "", detail: String = "") =
            Place.newBuilder()
                .setId("poi:op")
                .setName(name)
                .setCategory(category)
                .setIcon(icon)
                .setDetail(detail)
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setPos(coord(46.95, 7.44))
                .build()

        val santaLucia = poi("Toilets (Ristorante Santa Lucia)", category = "Toilets", icon = "toilets")
        assertEquals("Toilettes (Ristorante Santa Lucia)", searchPinTitle(santaLucia, "fr"))
        assertEquals("Ristorante Santa Lucia", searchPinCaption(santaLucia, "fr"))
        assertEquals("Ristorante Santa Lucia", searchPinCaption(santaLucia, "de-CH"))
        assertEquals("Ristorante Santa Lucia", searchPinCaption(santaLucia, "it"))
        assertEquals("Ristorante Santa Lucia", searchPinCaption(santaLucia, "en"))
        assertEquals(SearchPinLabelTier.OPERATOR, searchPinLabelTier(santaLucia))
        assertEquals("Toilets (Ristorante Santa Lucia)", santaLucia.name)

        val localizedInput = poi("Toilettes (Stadt Bern)", category = "Toilets", icon = "toilets")
        assertEquals("Stadt Bern", searchPinCaption(localizedInput, "fr"))
        assertEquals(SearchPinLabelTier.OPERATOR, searchPinLabelTier(localizedInput))

        val iconOnly = poi("Toilets (Confiserie Tschirren)", icon = "toilets")
        assertEquals("Confiserie Tschirren", searchPinCaption(iconOnly, "fr"))

        val nestedParens = poi("Toilets (BLS AG (bls))", category = "Toilets")
        assertEquals("BLS AG (bls)", searchPinCaption(nestedParens, "fr"))

        val atm = poi("Cash machine (UBS)", category = "Cash machine", icon = "atm")
        assertEquals("Bancomat (UBS)", searchPinTitle(atm, "fr"))
        assertEquals("UBS", searchPinCaption(atm, "fr"))
        assertEquals(SearchPinLabelTier.OPERATOR, searchPinLabelTier(atm))

        // Actual proper names (with or without parentheses), stations, and exact parenthesized kinds stay intact.
        val realVenue = poi("Ristorante Santa Lucia (Bärenplatz)", category = "Restaurant", icon = "restaurant")
        assertEquals("Ristorante Santa Lucia (Bärenplatz)", searchPinCaption(realVenue, "fr"))
        assertEquals(SearchPinLabelTier.REAL, searchPinLabelTier(realVenue))

        val coop = poi("Coop (Bahnhof)", category = "Supermarket", icon = "shop")
        assertEquals("Coop (Bahnhof)", searchPinCaption(coop, "fr"))
        assertEquals(SearchPinLabelTier.REAL, searchPinLabelTier(coop))

        val namedRestaurant = poi("Restaurant Löwen (Garten)", category = "Restaurant", icon = "restaurant")
        assertEquals("Restaurant Löwen (Garten)", searchPinCaption(namedRestaurant, "fr"))
        assertEquals(SearchPinLabelTier.REAL, searchPinLabelTier(namedRestaurant))

        val doubleGroup = poi("Toilets (A) (B)", category = "Toilets")
        assertEquals("Toilettes (A) (B)", searchPinCaption(doubleGroup, "fr"))
        assertEquals(SearchPinLabelTier.REAL, searchPinLabelTier(doubleGroup))

        val trailingText = poi("Toilets (Stadt Bern) Ost", category = "Toilets")
        assertEquals("Toilets (Stadt Bern) Ost", searchPinCaption(trailingText, "fr"))

        val emptyOp = poi("Toilets ()", category = "Toilets")
        assertEquals("Toilettes ()", searchPinCaption(emptyOp, "fr"))

        val exactAed = poi("Defibrillator (AED)", category = "Defibrillator (AED)")
        assertEquals("Défibrillateur (DEA)", searchPinCaption(exactAed, "fr"))

        val exactAtm = poi("Cash machine (ATM)", category = "Cash machine")
        assertEquals("Bancomat", searchPinCaption(exactAtm, "fr"))

        val bareToilet = poi("Toilets", category = "Toilets", icon = "toilets")
        assertEquals("Toilettes", searchPinCaption(bareToilet, "fr"))
        assertEquals(SearchPinLabelTier.GENERIC, searchPinLabelTier(bareToilet))

        val station =
            Place.newBuilder()
                .setId("st:1")
                .setName("Bern (Marzilibahn)")
                .setCategory("Station")
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .setPos(coord(46.95, 7.44))
                .build()
        assertEquals("Bern (Marzilibahn)", searchPinCaption(station, "fr"))
        assertEquals(SearchPinLabelTier.REAL, searchPinLabelTier(station))
    }

    @Test
    fun labelPriorityFavorsSelectedThenRealNamesThenOperatorThenGeneric() {
        val w = floatArrayOf(100f, 100f)
        // Real name (index 1) wins label space over earlier generated operator caption (index 0); both stay tappable.
        val realOverOp =
            placeWith(
                500f,
                400f,
                530f,
                400f,
                labelW = w,
                labelTier = byteArrayOf(SearchPinLabelTier.OPERATOR, SearchPinLabelTier.REAL),
                groups = intArrayOf(0, 0),
            )
        assertTrue(realOverOp.visible[0] && realOverOp.visible[1])
        assertFalse(realOverOp.labeled[0])
        assertTrue(realOverOp.labeled[1])
        assertEquals(0, realOverOp.hit(500f, 400f, 0f))
        assertEquals(1, realOverOp.hit(530f, 400f, 0f))

        // Operator caption (index 1) wins over earlier bare generic caption (index 0).
        val opOverGeneric =
            placeWith(
                500f,
                400f,
                530f,
                400f,
                labelW = w,
                labelTier = byteArrayOf(SearchPinLabelTier.GENERIC, SearchPinLabelTier.OPERATOR),
                groups = intArrayOf(0, 0),
            )
        assertFalse(opOverGeneric.labeled[0])
        assertTrue(opOverGeneric.labeled[1])

        // Selected operator pin beats an adjacent real name.
        val selOverReal =
            placeWith(
                500f,
                400f,
                530f,
                400f,
                selectedIndex = 0,
                labelW = w,
                labelTier = byteArrayOf(SearchPinLabelTier.OPERATOR, SearchPinLabelTier.REAL),
                groups = intArrayOf(0, 0),
            )
        assertTrue(selOverReal.labeled[0])
        assertFalse(selOverReal.labeled[1])

        // Selected pin whose below label would cover a neighbour disc flips cleanly above instead.
        val selFlips =
            placeWith(
                500f,
                300f,
                500f,
                332f,
                selectedIndex = 0,
                labelW = floatArrayOf(110f, 90f),
            )
        assertTrue(selFlips.labeled[0])
        assertEquals(266.5f, selFlips.labelTop[0], 1e-3f)
        assertTrue(selFlips.labeled[1])
    }

    @Test
    fun labelsAvoidLowerStartCreditsChipAndTallSheetInsetsWithoutLosingTaps() {
        val w = floatArrayOf(100f)
        // Half-height sheet (50% of viewport) must not be capped at 40%: label flips above the disc.
        val halfSheet = placeWith(500f, 480f, labelW = w, insetBottom = 500f)
        assertTrue(halfSheet.labeled[0])
        assertEquals(450f, halfSheet.labelTop[0], 1e-3f)

        // Lower-left pin above a 200px sheet would collide with the 40dp credits chip -> flips above.
        val overCredits = placeWith(120f, 750f, labelW = w, insetBottom = 200f)
        assertTrue(overCredits.labeled[0])
        assertEquals(720f, overCredits.labelTop[0], 1e-3f)
        assertEquals(0, overCredits.hit(120f, 750f, 0f))
        assertEquals(0, overCredits.hit(120f, 727f, 0f))

        // Lower-right pin at the same y is clear of the lower-left credits chip and stays below.
        val clearRight = placeWith(850f, 750f, labelW = w, insetBottom = 200f)
        assertTrue(clearRight.labeled[0])
        assertEquals(766f, clearRight.labelTop[0], 1e-3f)

        // Attribution expands with system text. Use its measured bounds on
        // either side instead of the fallback width for ordinary text.
        val large = placeWith(850f, 750f, labelW = w, insetBottom = 200f, creditWidthPx = 885, creditHeightPx = 53)
        assertEquals(720f, large.labelTop[0], 1e-3f)
        val largeRtl =
            placeWith(150f, 750f, labelW = w, insetBottom = 200f, creditWidthPx = 885, creditHeightPx = 53, rtl = true)
        assertEquals(720f, largeRtl.labelTop[0], 1e-3f)

        // RTL mirrors the credits chip to the lower-right corner.
        val rtl = placeWith(880f, 750f, 120f, 750f, labelW = floatArrayOf(100f, 100f), insetBottom = 200f, rtl = true)
        assertEquals(720f, rtl.labelTop[0], 1e-3f)
        assertEquals(766f, rtl.labelTop[1], 1e-3f)

        // Two-line hiking credits reserves 44dp instead of 40dp.
        val oneLine = placeWith(120f, 726f, labelW = w, insetBottom = 200f, twoLineCredits = false)
        assertEquals(742f, oneLine.labelTop[0], 1e-3f)
        val twoLine = placeWith(120f, 726f, labelW = w, insetBottom = 200f, twoLineCredits = true)
        assertEquals(696f, twoLine.labelTop[0], 1e-3f)

        // Pin seated inside the credits band: unselected label drops, disc remains visible & tappable.
        val insideBand = placeWith(120f, 785f, labelW = w, insetBottom = 200f)
        assertTrue(insideBand.visible[0])
        assertFalse(insideBand.labeled[0])
        assertEquals(0, insideBand.hit(120f, 785f, 0f))

        // Selected pin inside the credits band stays visible and flips above the sheet rather than behind it.
        val selInsideBand = placeWith(120f, 785f, selectedIndex = 0, labelW = w, insetBottom = 200f)
        assertTrue(selInsideBand.labeled[0])
        assertEquals(751.5f, selInsideBand.labelTop[0], 1e-3f)
    }

    @Test
    fun entryCapAndBoundedCacheEnforceLimitsWhilePreservingSelection() {
        val many =
            (0 until 150).map { i ->
                Place.newBuilder()
                    .setId("poi:$i")
                    .setName("Place $i")
                    .setPos(coord(46.90 + i * 1e-4, 7.40 + i * 1e-4))
                    .build()
            }
        val capped = resolveSearchPinEntries(many, selected = many[142], maxPins = SearchPinsMetrics.MAX_PINS)
        assertEquals(SearchPinsMetrics.MAX_PINS, capped.size)
        assertTrue(capped.any { it.selected && it.place.id == "poi:142" })

        val cache = BoundedSpriteCache<Int>(maxEntries = 3)
        cache.put("a", 1)
        cache.put("b", 2)
        cache.put("c", 3)
        assertEquals(1, cache["a"]) // touches "a" so "b" becomes LRU
        cache.put("d", 4)
        assertEquals(3, cache.size)
        assertNull(cache["b"])
        assertNotNull(cache["a"])
        cache.retainAll(setOf("d"))
        assertEquals(1, cache.size)
        assertEquals(4, cache["d"])
        cache.clear()
        assertEquals(0, cache.size)
    }
}

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SearchPinsViewTest {

    private class Queue : CoroutineDispatcher() {
        val tasks = ArrayDeque<Runnable>()

        override fun dispatch(context: CoroutineContext, block: Runnable) {
            tasks.add(block)
        }

        fun drain() {
            while (tasks.isNotEmpty()) tasks.removeFirst().run()
        }
    }

    private var nowMs = 1_000L
    private val queue = Queue()
    private val context: Context = ApplicationProvider.getApplicationContext()
    private val scope = CoroutineScope(Dispatchers.Unconfined)
    private val view =
        SearchPinsLayer(context, scope, queue, clockMs = { nowMs }).apply {
            setViewportSize(1000, 1000)
        }
    private val dp = context.resources.displayMetrics.density

    // 1e-4° -> 10 px around 46.95 / 7.44, north up.
    private fun at(x: Float, y: Float) = coord(46.95 - y / 1e5, 7.44 + x / 1e5)

    private val flat: (DoubleArray, DoubleArray) -> Unit = { coords, out ->
        for (i in 0 until coords.size / 2) {
            out[i * 2] = (coords[i * 2 + 1] - 7.44) * 1e5
            out[i * 2 + 1] = (46.95 - coords[i * 2]) * 1e5
        }
    }

    private fun poi(
        id: String,
        x: Float,
        y: Float,
        name: String = "Place $id",
        category: String = "Toilets",
        icon: String = "toilets",
    ): Place =
        Place.newBuilder()
            .setId("poi:$id")
            .setKind(PlaceKind.PLACE_KIND_POI)
            .setName(name)
            .setCategory(category)
            .setIcon(icon)
            .setPos(at(x, y))
            .build()

    @Test
    fun publicApiSignaturesMatchContract() {
        val standalone = SearchPinsLayer(context, scope)
        val setFn: (List<Place>, Place?, String, Boolean, Boolean) -> Unit = standalone::setPlaces
        val insetsFn: (Float, Float, Float, Float, Boolean, Boolean) -> Unit = standalone::setSafeInsets
        val camFn: (MapLibreMap) -> Unit = standalone::onCamera
        val hitFn: (Float, Float, Float, MapLibreMap?) -> Place? = standalone::hit
        val relFn: () -> Unit = standalone::release
        val memFn: () -> Unit = standalone::onLowMemory
        assertNotNull(setFn)
        assertNotNull(insetsFn)
        assertNotNull(camFn)
        assertNotNull(hitFn)
        assertNotNull(relFn)
        assertNotNull(memFn)
        standalone.release()
    }

    @Test
    fun avoidsStaleHitsImmediatelyWhenANewQueryStartsOrCancels() {
        val oldPin = poi("old", 400f, 400f, name = "Café Federal", category = "Café", icon = "cafe")
        val newPin = poi("new", 700f, 700f, name = "Apotheke Bern", category = "Pharmacy", icon = "pharmacy")

        view.onCamera(16.0, 0.0, 500f, flat)
        view.setPlaces(listOf(oldPin), null, "de", dark = false, satellite = false)
        assertNull(view.hit(400f, 400f, 12f * dp))
        queue.drain()
        assertSame(oldPin, view.hit(400f, 400f, 0f))

        // New query starts: old hit MUST clear immediately before off-main queue drains.
        view.setPlaces(listOf(newPin), null, "de", dark = false, satellite = false)
        assertNull(view.hit(400f, 400f, 20f * dp))
        assertNull(view.hit(700f, 700f, 20f * dp))

        queue.drain()
        assertNull(view.hit(400f, 400f, 20f * dp))
        assertSame(newPin, view.hit(700f, 700f, 0f))

        // Rapid query -> empty clear while queued leaves zero ghosts once drained.
        val transient = poi("temp", 250f, 250f)
        view.setPlaces(listOf(transient), null, "de", dark = false, satellite = false)
        view.setPlaces(emptyList(), null, "de", dark = false, satellite = false)
        assertNull(view.hit(700f, 700f, 16f * dp))
        queue.drain()
        assertNull(view.hit(250f, 250f, 16f * dp))
        assertEquals(0, view.pinCount)
    }

    @Test
    fun localizesUnnamedTitlesEllipsizesAt120DpAndUpdatesSameQuerySelectionSynchronously() {
        val nette = poi("1", 300f, 300f, name = "Nette Toilette")
        val stacked = poi("4", 300f + 6f * dp, 300f, name = "Toilets")
        val unnamed = poi("5", 650f, 300f, name = "Toilets")
        val longName =
            poi(
                "6",
                650f,
                650f,
                name = "Toilettes publiques de la Grande Place de la Gare Centrale de Berne Ouest",
            )

        view.onCamera(15.5, 0.0, 500f, flat)
        view.setPlaces(listOf(nette, stacked, unnamed, longName), null, "fr", dark = false, satellite = false)
        queue.drain()

        assertEquals("Nette Toilette", view.renderedTitleOf(nette))
        assertEquals("Toilettes", view.renderedTitleOf(unnamed))
        assertSame(nette, view.hit(300f, 300f, 0f))
        assertSame(unnamed, view.hit(650f, 300f, 8f * dp))

        // Selecting the stacked pin within the same query flips priority immediately without background wait.
        view.setPlaces(listOf(nette, stacked, unnamed, longName), stacked, "fr", dark = false, satellite = false)
        assertTrue(queue.tasks.isEmpty())
        assertSame(stacked, view.hit(300f + 6f * dp, 300f, 0f))
    }

    @Test
    fun emitsGeoJsonAcrossLightDarkSatelliteRtlAndReducedMotionAndCleansUpOnLowMemoryAndRelease() {
        val cafe = poi("c", 260f, 280f, name = "Café des Alpes", category = "Café", icon = "cafe")
        val market = poi("m", 600f, 280f, name = "Migros", category = "Supermarket", icon = "shop")
        view.onCamera(16.0, 0.0, 500f, flat)
        view.setPlaces(listOf(cafe, market), cafe, "fr", dark = false, satellite = false)
        queue.drain()
        val spritesAfterFirstQuery = view.spriteCount
        assertTrue(spritesAfterFirstQuery >= 4)

        // Second query with a single toilet icon keeps previous sprites cached until onLowMemory().
        val rtlWc = poi("rtl", 500f, 500f, name = "שירותים ציבוריים ליד התחנה")
        view.reducedMotion = true
        view.setPlaces(listOf(rtlWc), rtlWc, "fr", dark = false, satellite = false)
        queue.drain()
        assertTrue(view.spriteCount > 2)

        val lightProps =
            JSONObject(view.currentGeoJson).getJSONArray("features").getJSONObject(0).getJSONObject("properties")
        assertTrue(lightProps.getString("icon").endsWith(":0"))
        assertTrue(lightProps.getBoolean("selected"))
        assertEquals(SearchPinsMetrics.SELECTED_SCALE.toDouble(), lightProps.getDouble("scale"), 1e-2)
        assertTrue(lightProps.getDouble("haloRadius") > 20.0)

        // Satellite & Dark switches update synchronously without rebuilding the PinSet.
        view.setPlaces(listOf(rtlWc), rtlWc, "fr", dark = false, satellite = true)
        assertTrue(queue.tasks.isEmpty())
        val satProps =
            JSONObject(view.currentGeoJson).getJSONArray("features").getJSONObject(0).getJSONObject("properties")
        assertTrue(satProps.getString("icon").endsWith(":0"))

        view.setPlaces(listOf(rtlWc), rtlWc, "fr", dark = true, satellite = false)
        assertTrue(queue.tasks.isEmpty())
        val darkProps =
            JSONObject(view.currentGeoJson).getJSONArray("features").getJSONObject(0).getJSONObject("properties")
        assertTrue(darkProps.getString("icon").endsWith(":1"))

        // Press feedback touch observer shrinks scale to 0.9x in GeoJSON and restores cleanly.
        val down = MotionEvent.obtain(nowMs, nowMs, MotionEvent.ACTION_DOWN, 500f, 500f, 0)
        val up = MotionEvent.obtain(nowMs, nowMs + 40L, MotionEvent.ACTION_UP, 500f, 500f, 0)
        view.onTouchFeedback(down)
        val pressedScale =
            JSONObject(view.currentGeoJson)
                .getJSONArray("features")
                .getJSONObject(0)
                .getJSONObject("properties")
                .getDouble("scale")
        assertEquals(
            (SearchPinsMetrics.SELECTED_SCALE * SearchPinsMetrics.PRESSED_SCALE).toDouble(),
            pressedScale,
            1e-2,
        )
        view.onTouchFeedback(up)
        val restoredScale =
            JSONObject(view.currentGeoJson)
                .getJSONArray("features")
                .getJSONObject(0)
                .getJSONObject("properties")
                .getDouble("scale")
        assertEquals(SearchPinsMetrics.SELECTED_SCALE.toDouble(), restoredScale, 1e-2)
        down.recycle()
        up.recycle()

        // onLowMemory drops unused cafe/shop sprites while retaining the active toilet pin.
        view.onLowMemory()
        assertEquals(2, view.spriteCount)
        assertEquals(1, view.visibleCount)
        assertSame(rtlWc, view.hit(500f, 500f, 0f))

        // release() clears pins, hits and sprite cache.
        view.release()
        assertEquals(0, view.pinCount)
        assertEquals(0, view.visibleCount)
        assertEquals(0, view.spriteCount)
        assertEquals(EMPTY_FEATURES, view.currentGeoJson)
        assertNull(view.hit(500f, 500f, 16f * dp))
    }

    @Test
    fun rendersOperatorCaptionsAvoidsCreditsWithHostInsetsAndRetainsIdentityAndAccessibility() {
        val hotelWc = poi("hotel", 120f * dp, 470f, name = "Toilets (Hotel-Restaurant Kreuz)")
        val santaLucia = poi("santa", 640f, 340f, name = "Toilets (Ristorante Santa Lucia)")
        val hygiene = poi("hyg", 400f, 280f, name = "Hygienecenter")
        val coop = poi("coop", 760f, 280f, name = "Coop (Bahnhof)", category = "Supermarket", icon = "shop")

        view.setSafeInsets(bottom = 480f)
        view.onCamera(15.5, 0.0, 260f, flat)
        view.setPlaces(listOf(hotelWc, santaLucia, hygiene, coop), null, "fr", dark = true, satellite = false)
        queue.drain()

        assertEquals("Hotel-Restaurant Kreuz", view.renderedTitleOf(hotelWc))
        assertEquals("Ristorante Santa Lucia", view.renderedTitleOf(santaLucia))
        assertEquals("Hygienecenter", view.renderedTitleOf(hygiene))
        assertEquals("Coop (Bahnhof)", view.renderedTitleOf(coop))
        assertEquals("Toilets (Hotel-Restaurant Kreuz)", hotelWc.name)
        assertEquals("Toilets (Ristorante Santa Lucia)", santaLucia.name)

        // Lower-left pin flips above its disc to clear the credits chip above the 480px sheet.
        assertTrue(view.isLabeled(hotelWc))
        val flippedTop = view.labelTopOf(hotelWc)
        assertTrue(flippedTop < 470f)
        val features = JSONObject(view.currentGeoJson).getJSONArray("features")
        assertEquals("bottom", features.getJSONObject(0).getJSONObject("properties").getString("anchor"))

        // Both disc and flipped caption hit the original unmutated Place instance.
        assertSame(hotelWc, view.hit(120f * dp, 470f, 0f))
        assertSame(hotelWc, view.hit(120f * dp, flippedTop + 4f * dp, 0f))
        assertSame(santaLucia, view.hit(640f, 340f, 0f))

        // Disc sprite density matches logical 40 dp box so MapLibre renders at exact size.
        val bmp = checkNotNull(renderDiscSprite(searchPinBadge(hotelWc, dark = true), dark = true, sizePx = 120))
        assertEquals(480, bmp.density)
    }

    /** The pins' source is written up to thirty times a second while a pin springs open. */
    @Test
    fun pinSourceIsValidJsonAndCheapToWriteAgain() {
        val layer =
            SearchPinsLayer(
                context,
                CoroutineScope(Dispatchers.Unconfined),
                work = Dispatchers.Unconfined,
                clockMs = { 10_000L },
            )
        layer.setViewportSize(1080, 2400)
        val name = "Café \"Bern\" \\ </b>\n\u0001"
        val places =
            List(60) { i ->
                Place.newBuilder()
                    .setId("p$i")
                    .setName(name)
                    .setKind(PlaceKind.PLACE_KIND_POI)
                    .setIcon("cafe")
                    .setPos(coord(46.948 + i / 10 * 0.001, 7.439 + i % 10 * 0.001))
                    .build()
            }
        layer.setPlaces(places, places.first(), "en")
        layer.onCamera(16.0, 0.0, 1000f) { coords, out ->
            for (i in 0 until coords.size / 2) {
                out[i * 2] = 60.0 + i % 10 * 90.0
                out[i * 2 + 1] = 120.0 + i / 10 * 180.0
            }
        }
        val features = JSONObject(layer.buildGeoJson(10_050L)).getJSONArray("features")
        assertEquals(60, features.length())
        val first = features.getJSONObject(0)
        assertEquals(places[0].pos.lon, first.getJSONObject("geometry").getJSONArray("coordinates").getDouble(0), 0.0)
        val labels = (0 until 60).map { features.getJSONObject(it).getJSONObject("properties") }
        assertTrue(labels.any { it.getString("label").startsWith("Café \"Bern\" \\ </b>") })
        assertTrue(labels.all { it.getDouble("scale") in 0.0..2.0 && it.getJSONArray("offset").length() == 2 })

        val memory = java.lang.management.ManagementFactory.getThreadMXBean() as com.sun.management.ThreadMXBean
        repeat(50) { layer.buildGeoJson(10_050L) }
        val before = memory.currentThreadAllocatedBytes
        repeat(100) { layer.buildGeoJson(10_050L) }
        val each = (memory.currentThreadAllocatedBytes - before) / 100
        layer.release()
        assertTrue("$each bytes for one write", each < 40_000)
    }
}
