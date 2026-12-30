package app.omniroute.santiago.map

import android.graphics.Color
import android.graphics.PointF
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import kante.v1.BBox
import kante.v1.Line
import kante.v1.LiveInfo
import kante.v1.LiveState
import kante.v1.Mode
import kante.v1.Onward
import kante.v1.Vehicle
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.pow
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class VehicleDrawingTest {
    @get:Rule val rules = SharedRules.use()

    private val originLat = 46.9488
    private val originLon = 7.4391
    private val kx = 111_195.0 * cos(Math.toRadians(originLat))
    private val ky = 111_195.0

    @Before
    fun resetCache() {
        VehicleGlyphCache.configure(lowMemory = false)
        VehicleGlyphCache.trim()
    }

    private fun planarProjector(
        pxPerMetre: Float,
        cx: Float = 320f,
        cy: Float = 320f,
    ): (DoubleArray, DoubleArray) -> Unit = { coords, out ->
        for (i in coords.indices step 2) {
            val eastM = (coords[i + 1] - originLon) * kx
            val northM = (coords[i] - originLat) * ky
            out[i] = cx + eastM * pxPerMetre
            out[i + 1] = cy - northM * pxPerMetre
        }
    }

    private fun atMetres(eastM: Double, northM: Double) = coord(originLat + northM / ky, originLon + eastM / kx)

    private fun vehicle(
        id: String,
        mode: Mode,
        name: String,
        category: String = "",
        operator: String = "",
        eastM: Double = 0.0,
        northM: Double = 0.0,
        heading: Float? = 90f,
        headsign: String = "Bern",
        extra: Boolean = false,
        liveState: LiveState = LiveState.LIVE_STATE_OBSERVED,
    ): Vehicle {
        val builder =
            Vehicle.newBuilder()
                .setTripId(id)
                .setServiceDate("2026-12-17")
                .setLine(Line.newBuilder().setMode(mode).setName(name).setCategory(category).setOperator(operator))
                .setHeadsign(headsign)
                .setPoint(atMetres(eastM, northM))
                .setExtra(extra)
                .setLive(liveState)
                .setLiveInfo(LiveInfo.newBuilder().setState(liveState))
        if (heading != null) builder.setHeading(heading)
        return builder.build()
    }

    /** Stands in for the vehicle layer's atlas: every sprite key gets the next free place. */
    private class Sprites : VehicleSprites {
        val keys = ArrayList<Any>()

        private fun slot(key: Any): Int {
            val at = keys.indexOf(key)
            if (at >= 0) return at
            keys.add(key)
            return keys.size - 1
        }

        override fun badge(key: VehicleBadgeKey) = slot(key)

        override fun headsign(key: VehicleHeadsignKey) = slot(key)

        override fun sector(key: VehicleSectorKey) = slot(key)
    }

    /** One step's scene, read back the way the vehicle layer reads it. */
    private class Stepped(val scene: MarkerScene, val sprites: Sprites, val step: VehicleStep) {
        val badgeKeys
            get() = sprites.keys.filterIsInstance<VehicleBadgeKey>()

        fun aside(badge: Int) = scene.badgeI[badge * MarkerScene.BADGE_I + 3] != 0

        fun icon(badge: Int) = sprites.keys[scene.badgeI[badge * MarkerScene.BADGE_I]] as VehicleBadgeKey

        fun pill(badge: Int) =
            scene.badgeI[badge * MarkerScene.BADGE_I + 1]
                .takeIf { it >= 0 }
                ?.let { sprites.keys[it] as VehicleBadgeKey }

        fun headsign(badge: Int) =
            scene.badgeI[badge * MarkerScene.BADGE_I + 2]
                .takeIf { it >= 0 }
                ?.let { (sprites.keys[it] as VehicleHeadsignKey).text }

        fun corners(car: Int) = scene.carI[car * MarkerScene.CAR_I]

        fun under(car: Int) = scene.carI[car * MarkerScene.CAR_I + 3] != 0

        fun height(car: Int) = scene.carF[car * MarkerScene.CAR_F + 16]

        fun alpha(car: Int) = scene.carF[car * MarkerScene.CAR_F + 17]

        fun raisedAlpha(car: Int) = scene.carF[car * MarkerScene.CAR_F + 18]
    }

    private fun VehicleDrawing.stepScene(
        visibleBounds: BBox?,
        zoom: Double,
        pxPerMetre: Float,
        density: Float,
        dark: Boolean,
        tunnels: TunnelNetwork?,
        nowMs: Long,
        engineNowS: Double,
        reducedMotion: Boolean = false,
        nightMap: Boolean = dark,
    ): Stepped {
        val scene = MarkerScene()
        scene.begin(originLon, originLat, dark, atlasGeneration = 0)
        val sprites = Sprites()
        val step =
            step(
                scene,
                sprites,
                visibleBounds,
                zoom,
                pxPerMetre,
                density,
                dark,
                tunnels,
                nowMs,
                engineNowS,
                reducedMotion,
                nightMap,
            )
        return Stepped(scene, sprites, step)
    }

    @Test
    fun zoom14EmitsCircularModeIconsAndMatchesWebTapFootprint() {
        val dp = 2f
        val pxPerM = 0.31f * dp
        val train = vehicle("t1", Mode.MODE_RAIL, "IC61", "IC", "SBB", eastM = -150.0, northM = 0.0)
        val boat = vehicle("b1", Mode.MODE_BOAT, "BAT", "BAT", "BLS", eastM = 150.0, northM = 0.0)
        val drawing = VehicleDrawing(listOf(VehicleMotion(train, null), VehicleMotion(boat, null)), 1_000L)
        val frame =
            drawing.stepScene(
                visibleBounds = null,
                zoom = 14.2,
                pxPerMetre = pxPerM,
                density = dp,
                dark = true,
                tunnels = null,
                nowMs = 2_000L,
                engineNowS = 100.0,
            )
        assertTrue(frame.step.hasVisibleVehicles)
        assertEquals(2, frame.scene.badges)
        assertTrue(frame.badgeKeys.size >= 2)
        // Below the zoom that names the line only the pictogram is placed.
        assertTrue((0 until 2).all { frame.pill(it) == null && frame.headsign(it) == null })
        for (key in frame.badgeKeys) {
            val sprite = checkNotNull(VehicleGlyphCache.badge(key, dp))
            assertTrue(sprite.bitmap.density >= 320)
            assertTrue(Color.alpha(sprite.bitmap.getPixel(sprite.bitmap.width / 2, sprite.bitmap.height / 2)) > 200)
        }
        // The badges sit where the vehicles are: 300 m apart, in the scene's Mercator metres.
        val apart = (frame.scene.badgeF[MarkerScene.BADGE_F] - frame.scene.badgeF[0]) / MarkerScene.stretch(originLat)
        assertEquals(300.0, abs(apart), 0.5)

        val proj = planarProjector(pxPerM)
        val trainX = 320f - 150f * pxPerM
        val boatX = 320f + 150f * pxPerM
        // Direct centre tap and edge tap within 16 dp tolerance both hit the vehicle.
        assertEquals("t1", drawing.hitAt(PointF(trainX, 320f), dp, pxPerM, 14.2, 0.0, true, project = proj)?.tripId)
        assertEquals(
            "b1",
            drawing.hitAt(PointF(boatX + 18f * dp, 320f), dp, pxPerM, 14.2, 0.0, true, project = proj)?.tripId,
        )
        assertNull(drawing.hitAt(PointF(320f, 320f), dp, pxPerM, 14.2, 0.0, true, project = proj))
    }

    @Test
    fun zoom15BernHubEmitsBodiesAndAllFloatingCircularBadgesWithoutCollisionDrop() {
        val dp = 2f
        val pxPerM = 0.62f * dp // zoom 15 at Bern latitude
        // Dense cluster like Bern HB / Hirschengraben: train, tram, bus, boat close together.
        val vTrain = vehicle("train", Mode.MODE_RAIL, "IC61", "IC", "SBB", eastM = 0.0, northM = 14.0, heading = 90f)
        val vTram = vehicle("tram", Mode.MODE_TRAM, "9", "T", "BERNMOBIL", eastM = 6.0, northM = 0.0, heading = 90f)
        val vBus = vehicle("bus", Mode.MODE_BUS, "12", "B", "BERNMOBIL", eastM = -8.0, northM = -14.0, heading = 90f)
        val vBoat = vehicle("boat", Mode.MODE_BOAT, "1", "BAT", "BLS", eastM = 90.0, northM = -40.0, heading = 90f)

        val drawing =
            VehicleDrawing(
                listOf(vTrain, vTram, vBus, vBoat).map { VehicleMotion(it, null) },
                received = 1_000L,
            )
        val frame =
            drawing.stepScene(
                visibleBounds = null,
                zoom = 15.2,
                pxPerMetre = pxPerM,
                density = dp,
                dark = true,
                tunnels = null,
                nowMs = 2_000L,
                engineNowS = 100.0,
            )
        assertTrue("all vehicles emit coach polygons", frame.scene.cars >= 10)
        assertTrue("multi-car vehicles emit bellows connectors", frame.scene.bellows > 0)

        // All 4 floating badges are emitted without collision drop.
        assertEquals(4, frame.scene.badges)
        assertTrue((0 until 4).all { !frame.aside(it) })

        val proj = planarProjector(pxPerM)
        val boatX = 320f + 90f * pxPerM
        val boatY = 320f + 40f * pxPerM
        // Tapping a vehicle body OR its floating badge selects that vehicle.
        assertEquals("boat", drawing.hitAt(PointF(boatX, boatY), dp, pxPerM, 15.2, 0.0, true, project = proj)?.tripId)
        assertEquals(
            "boat",
            drawing.hitAt(PointF(boatX, boatY - 28f), dp, pxPerM, 15.2, 0.0, true, project = proj)?.tripId,
        )

        // Closely spaced vehicles in the hub all stay tappable.
        val trainY = 320f - 14f * pxPerM
        val busY = 320f + 14f * pxPerM
        assertEquals(
            "train",
            drawing.hitAt(PointF(320f - 45f * pxPerM, trainY), dp, pxPerM, 15.2, 0.0, true, project = proj)?.tripId,
        )
        assertNotNull(drawing.hitAt(PointF(320f - 8f * pxPerM, busY), dp, pxPerM, 15.2, 0.0, true, project = proj))
    }

    @Test
    fun zoom16EmitsPillsAndZoom17EmitsHeadsignsWithoutSpuriousAnimation() {
        val dp = 2f
        val pxPerM = 2.46f * dp // zoom 17
        val vehicles =
            (1..5).map { i ->
                vehicle(
                    "v$i",
                    Mode.MODE_TRAM,
                    "${i + 5}",
                    "T",
                    "BERNMOBIL",
                    eastM = (i - 3) * 55.0,
                    northM = 0.0,
                    headsign = "Wabern $i",
                )
            }
        val drawing = VehicleDrawing(vehicles.map { VehicleMotion(it, null) }, received = 1_000L)
        val frame =
            drawing.stepScene(
                visibleBounds = null,
                zoom = 17.0,
                pxPerMetre = pxPerM,
                density = dp,
                dark = false,
                tunnels = null,
                nowMs = 2_000L,
                engineNowS = 100.0,
            )
        assertFalse("stationary vehicles must not trigger animation ticks", drawing.animating)
        assertFalse(frame.step.hasVisibleMoving)

        assertEquals(5, frame.scene.badges)
        assertEquals((1..5).map { "→ Wabern $it" }.toSet(), (0 until 5).map { frame.headsign(it) }.toSet())
        for (badge in 0 until 5) {
            assertNotNull(frame.pill(badge))
            assertNotEquals("the pill is another sprite than the circular icon", frame.icon(badge), frame.pill(badge))
        }
        val pillKeys = frame.badgeKeys.filter { it.label.isNotEmpty() }
        assertEquals(5, pillKeys.size)
        for (key in pillKeys) {
            val sprite = checkNotNull(VehicleGlyphCache.badge(key, dp))
            assertTrue(sprite.widthDp > VehicleGlyphMetrics.BADGE_HEIGHT_DP)
        }
    }

    @Test
    fun overImageryInDarkModeTheHeadsignKeepsTheDayMapsColoursAndThePillTheDarkOnes() {
        val dp = 2f
        val tram = vehicle("v1", Mode.MODE_TRAM, "6", "T", "BERNMOBIL", eastM = 0.0, northM = 0.0, headsign = "Wabern")
        fun stepped(nightMap: Boolean) =
            VehicleDrawing(listOf(VehicleMotion(tram, null)), received = 1_000L)
                .stepScene(
                    visibleBounds = null,
                    zoom = 17.0,
                    pxPerMetre = 2.46f * dp,
                    density = dp,
                    dark = true,
                    tunnels = null,
                    nowMs = 2_000L,
                    engineNowS = 100.0,
                    nightMap = nightMap,
                )
        val imagery = stepped(nightMap = false)
        assertEquals(listOf(false), imagery.sprites.keys.filterIsInstance<VehicleHeadsignKey>().map { it.dark })
        assertTrue(checkNotNull(imagery.pill(0)).dark)
        val night = stepped(nightMap = true)
        assertEquals(listOf(true), night.sprites.keys.filterIsInstance<VehicleHeadsignKey>().map { it.dark })
        assertTrue(checkNotNull(night.pill(0)).dark)
    }

    @Test
    fun aLongHeadsignWrapsIntoLinesOfAboutEqualWidthAndAShortOneStaysWhole() {
        // (every letter 6 dp wide: 110 dp hold 18 letters)
        val width = { text: String -> text.length * 6f }
        assertEquals(listOf("→ Wabern"), VehicleGlyphCache.wrapHeadsign("→ Wabern", width))
        assertEquals(
            listOf("→ Zürich Altstetten,", "Bahnhof N"),
            VehicleGlyphCache.wrapHeadsign("→ Zürich Altstetten, Bahnhof N", width),
        )
        assertEquals(
            listOf("Donaudampfschifffahrtsgesellschaft"),
            VehicleGlyphCache.wrapHeadsign("Donaudampfschifffahrtsgesellschaft", width),
        )
        val three = VehicleGlyphCache.wrapHeadsign("→ Zürich Flughafen, Fracht und noch ein Stück weiter", width)
        assertEquals("→ Zürich Flughafen, Fracht und noch ein Stück weiter", three.joinToString(" "))
        assertEquals(3, three.size)
        for (line in three) assertTrue(line, width(line) <= VehicleGlyphMetrics.HEADSIGN_WRAP_DP + 30f)

        val dp = 2f
        val short = checkNotNull(VehicleGlyphCache.headsign(VehicleHeadsignKey("→ Wabern", dark = false), dp))
        val long =
            checkNotNull(
                VehicleGlyphCache.headsign(VehicleHeadsignKey("→ Zürich Altstetten, Bahnhof N", dark = false), dp),
            )
        assertEquals(VehicleGlyphMetrics.HEADSIGN_HEIGHT_DP, short.heightDp, 0.5f)
        assertEquals(VehicleGlyphMetrics.HEADSIGN_HEIGHT_DP + VehicleGlyphMetrics.HEADSIGN_LINE_DP, long.heightDp, 0.5f)
    }

    @Test
    fun closeZoom18Tilted3dEmitsExtrudedCoachesAndTappableRoofFootprints() {
        val dp = 2f
        val pxPerM = 4.91f * dp // zoom 18
        val camera =
            MapProjection3d(
                640,
                640,
                dp.toDouble(),
                originLon,
                originLat,
                18.0,
                15.0,
                45.0,
                36.86989764584402,
                320.0,
                320.0,
            )
        val tram =
            vehicle(
                "t9",
                Mode.MODE_TRAM,
                "9",
                "T",
                "BERNMOBIL",
                eastM = 0.0,
                northM = 0.0,
                heading = 90f,
                headsign = "Wabern",
            )
        val drawing = VehicleDrawing(listOf(VehicleMotion(tram, null, selected = true)), received = 1_000L)
        val frame =
            drawing.stepScene(
                visibleBounds = null,
                zoom = 18.0,
                pxPerMetre = pxPerM,
                density = dp,
                dark = true,
                tunnels = null,
                nowMs = 2_000L,
                engineNowS = 100.0,
            )
        assertEquals(7, frame.scene.cars)
        assertTrue((0 until 7).all { frame.height(it) > 3.0f })
        assertTrue((0 until 7).all { frame.raisedAlpha(it) == 0.96f })

        assertEquals(1, frame.scene.focuses)
        assertEquals("→ Wabern", frame.headsign(0))

        val tmp = FloatArray(2)
        val proj: (DoubleArray, DoubleArray) -> Unit = { coords, out ->
            for (i in coords.indices step 2) {
                camera.projectMetres(camera.east(coords[i + 1]), camera.north(coords[i]), 0.0, tmp, 0)
                out[i] = tmp[0].toDouble()
                out[i + 1] = tmp[1].toDouble()
            }
        }
        // Tapping the tilted 3D carriage roof/side selects the tram.
        assertEquals("t9", drawing.hitAt(PointF(320f, 308f), dp, pxPerM, 18.0, 45.0, true, project = proj)?.tripId)
    }

    @Test
    fun tunnelUndergroundEmitsDimmedFlatFeaturesForTunnelStyling() {
        val dp = 2f
        val pxPerM = 2.46f * dp
        val box = BBox.newBuilder().setSouthWest(atMetres(-200.0, -200.0)).setNorthEast(atMetres(200.0, 200.0)).build()
        val tunnels =
            TunnelNetwork(
                box,
                17.0,
                listOf(
                    TransportLine("rail", tunnel = true, points = listOf(atMetres(-150.0, 0.0), atMetres(150.0, 0.0))),
                ),
            )
        val train = vehicle("u1", Mode.MODE_RAIL, "S1", "S", "BLS", eastM = 0.0, northM = 0.0, heading = 90f)
        val drawing = VehicleDrawing(listOf(VehicleMotion(train, null)), received = 1_000L)

        val surface =
            drawing.stepScene(
                visibleBounds = null,
                zoom = 17.0,
                pxPerMetre = pxPerM,
                density = dp,
                dark = true,
                tunnels = null,
                nowMs = 2_000L,
                engineNowS = 100.0,
            )
        val tunnel =
            drawing.stepScene(
                visibleBounds = null,
                zoom = 17.0,
                pxPerMetre = pxPerM,
                density = dp,
                dark = true,
                tunnels = tunnels,
                nowMs = 2_000L,
                engineNowS = 100.0,
            )
        assertTrue(surface.scene.cars > 0)
        assertEquals(surface.scene.cars, tunnel.scene.cars)

        assertTrue(
            (0 until surface.scene.cars).all {
                !surface.under(it) &&
                    surface.raisedAlpha(it) == 0.96f &&
                    surface.alpha(it) > 0.9f &&
                    surface.height(it) > 3.0f
            },
        )
        assertTrue(
            (0 until tunnel.scene.cars).all {
                tunnel.under(it) &&
                    tunnel.raisedAlpha(it) == 0.50f &&
                    tunnel.alpha(it) in 0.45f..0.55f &&
                    tunnel.height(it) <= 0.25f
            },
        )
    }

    @Test
    fun placeResultsTemporarilyOwnLabelsWithoutDroppingTheLiveFleet() {
        val bus = vehicle("bus", Mode.MODE_BUS, "10", "B", "BERNMOBIL", eastM = 0.0, northM = 0.0, heading = 90f)
        val drawing = VehicleDrawing(listOf(VehicleMotion(bus, null)), received = 1_000L)
        val proj = planarProjector(1.24f)
        fun step(focus: Boolean): Stepped {
            drawing.placesInFocus = focus
            val frame =
                drawing.stepScene(
                    visibleBounds = null,
                    zoom = 15.2,
                    pxPerMetre = 1.24f,
                    density = 2f,
                    dark = false,
                    tunnels = null,
                    nowMs = 2_000L,
                    engineNowS = 100.0,
                )
            assertEquals("bus", drawing.hitAt(PointF(320f, 320f), 2f, 1.24f, 15.2, 0.0, false, project = proj)?.tripId)
            return frame
        }
        val normal = step(false)
        val focused = step(true)
        val restored = step(false)

        assertEquals(1, normal.scene.badges)
        assertEquals(1, focused.scene.badges)
        assertFalse(normal.aside(0))
        assertTrue(focused.aside(0))
        assertFalse(restored.aside(0))
        // Set aside, a vehicle keeps its pictogram ready but no pill: the place pins own the labels.
        assertNotNull(normal.pill(0))
        assertNull(focused.pill(0))

        assertTrue(focused.scene.cars > 0)
        assertTrue((0 until focused.scene.cars).all { focused.raisedAlpha(it) == 0.30f && focused.alpha(it) == 0.30f })
    }

    @Test
    fun selectedVehicleHidesAsideBadgesAndFallbackDiscStaysTappable() {
        val dp = 2f
        val pxPerM = 0.62f * dp
        val focused =
            vehicle("focus", Mode.MODE_BUS, "10", "B", "BERNMOBIL", eastM = -60.0, northM = 0.0, heading = null)
        val aside = vehicle("aside", Mode.MODE_BUS, "12", "B", "BERNMOBIL", eastM = 60.0, northM = 0.0, heading = 90f)
        val drawing =
            VehicleDrawing(
                listOf(VehicleMotion(aside, null, selected = false), VehicleMotion(focused, null, selected = true)),
                received = 1_000L,
            )
        val frame =
            drawing.stepScene(
                visibleBounds = null,
                zoom = 15.2,
                pxPerMetre = pxPerM,
                density = dp,
                dark = true,
                tunnels = null,
                nowMs = 2_000L,
                engineNowS = 100.0,
            )
        assertEquals("focused vehicle without heading emits fallback disc", 1, frame.scene.discs)
        assertEquals("focused vehicle emits focus ring", 1, frame.scene.focuses)
        assertEquals(2, frame.scene.badges)
        // The selected vehicle comes last, so its badge is drawn over the others; the one set aside shows no badge.
        assertTrue(frame.aside(0))
        assertFalse(frame.aside(1))

        val proj = planarProjector(pxPerM)
        val focusX = 320f - 60f * pxPerM
        val asideX = 320f + 60f * pxPerM
        assertEquals("focus", drawing.hitAt(PointF(focusX, 320f), dp, pxPerM, 15.2, 0.0, true, project = proj)?.tripId)
        assertEquals("aside", drawing.hitAt(PointF(asideX, 320f), dp, pxPerM, 15.2, 0.0, true, project = proj)?.tripId)
    }

    @Test
    fun zoom16BernTramAndArticulatedBusEmitMultiCarTaperedCoachPolygonsAndBellows() {
        val dp = 2.625f
        val zoom = 16.2
        val pxPerM = (dp * 2.0.pow(zoom) / 78271.51696 / cos(Math.toRadians(originLat))).toFloat()
        val tram = vehicle("tram9", Mode.MODE_TRAM, "9", "T", "BERNMOBIL", eastM = 0.0, northM = -20.0, heading = 90f)
        val bus = vehicle("bus10", Mode.MODE_BUS, "10", "B", "BERNMOBIL", eastM = 0.0, northM = 45.0, heading = 90f)
        val drawing = VehicleDrawing(listOf(VehicleMotion(tram, null), VehicleMotion(bus, null)), received = 1_000L)
        val frame =
            drawing.stepScene(
                visibleBounds = null,
                zoom = zoom,
                pxPerMetre = pxPerM,
                density = dp,
                dark = true,
                tunnels = null,
                nowMs = 2_000L,
                engineNowS = 100.0,
            )
        // Tram 9 (7 cars, 6 bellows) + Articulated Bus 10 (2 cars, 1 bellows) = 9 cars, 7 bellows.
        assertEquals(9, frame.scene.cars)
        assertEquals(7, frame.scene.bellows)
        assertTrue((0 until 9).all { frame.height(it) > 2.5f })
        // A front cab tapers: six corners against the four of a plain coach.
        assertTrue((0 until 9).any { frame.corners(it) >= 6 })
        assertTrue((0 until 9).any { frame.corners(it) == 4 })
        // The tram's coaches are as wide and long on the map as its body says, in true metres.
        val k = MarkerScene.stretch(originLat)
        val f = frame.scene.carF
        var longest = 0.0
        for (car in 0 until 9) {
            val at = car * MarkerScene.CAR_F
            for (corner in 1 until frame.corners(car)) {
                longest =
                    max(
                        longest,
                        hypot(
                            (f[at + 2 * corner] - f[at]).toDouble(),
                            (f[at + 2 * corner + 1] - f[at + 1]).toDouble(),
                        ) / k,
                    )
            }
        }
        assertTrue("a coach is between 3 and 30 m across its corners: $longest", longest in 3.0..30.0)
    }

    @Test
    fun snapshotSwapCarriesGlidedPositionAndFollowPointWithoutJumping() {
        val dp = 2f
        val pxPerM = 1.24f
        val start = atMetres(-200.0, 0.0)
        val end = atMetres(200.0, 0.0)
        val line =
            Line.newBuilder().setMode(Mode.MODE_TRAM).setName("9").setCategory("T").setOperator("BERNMOBIL").build()
        val sharedLayout = FleetLayout()
        val proj = planarProjector(pxPerM)

        val v1 =
            Vehicle.newBuilder()
                .setTripId("glide-9")
                .setServiceDate("2026-12-17")
                .setLine(line)
                .setFrom(start)
                .setTo(end)
                .setDep(0)
                .setArr(100)
                .setNextSeq(2)
                .setFrac(0.20f)
                .setLive(LiveState.LIVE_STATE_OBSERVED)
                .build()
        val d1 =
            VehicleDrawing(listOf(VehicleMotion(v1, engineTime = 20, selected = true, receivedAt = 1_000L)), 1_000L)
        d1.attachLayout(sharedLayout)
        d1.stepScene(null, 16.0, pxPerM, dp, true, null, 1_000L, 20.0)

        // 20% along [-200..+200] is -120 m east of centre.
        val initialX = 320f - 120f * pxPerM
        assertEquals("glide-9", d1.hitAt(PointF(initialX, 320f), dp, pxPerM, 16.0, 0.0, true, project = proj)?.tripId)

        // Swap to a new VehicleDrawing whose raw answer jumps 180 m ahead to frac = 0.65 (+60 m east).
        val v2 = v1.toBuilder().setFrac(0.65f).build()
        val d2 =
            VehicleDrawing(listOf(VehicleMotion(v2, engineTime = 20, selected = true, receivedAt = 1_033L)), 1_033L)
        d2.attachLayout(sharedLayout)
        d2.stepScene(null, 16.0, pxPerM, dp, true, null, 1_033L, 20.033)

        val jumpedX = 320f + 60f * pxPerM
        assertTrue(d2.animating)
        assertEquals(
            "vehicle stays near its carried position on swap",
            "glide-9",
            d2.hitAt(PointF(initialX, 320f), dp, pxPerM, 16.0, 0.0, true, exact = true, project = proj)?.tripId,
        )
        assertNull(
            "vehicle must not teleport to raw +60 m answer on swap",
            d2.hitAt(PointF(jumpedX, 320f), dp, pxPerM, 16.0, 0.0, true, exact = true, project = proj),
        )

        val followNow = checkNotNull(d2.followPointAt(v2.key, ahead = 0.0, nowMs = 1_033L, engineNowS = 20.033))
        val followEastM = (followNow.lonE7 / 1e7 - originLon) * kx
        assertTrue(
            "follow camera also tracks glided position instead of jumping (got $followEastM m)",
            followEastM < -110.0,
        )
    }

    @Test
    fun twoSameDirectionTramsAtSamePlatformQueueInsteadOfDoubling() {
        val dp = 2f
        val pxPerM = 2.0f
        val platform = atMetres(0.0, 0.0)
        val onwardStop = atMetres(200.0, 0.0)
        val line9 =
            Line.newBuilder().setMode(Mode.MODE_TRAM).setName("9").setCategory("T").setOperator("BERNMOBIL").build()
        val line6 =
            Line.newBuilder().setMode(Mode.MODE_TRAM).setName("6").setCategory("T").setOperator("BERNMOBIL").build()

        val first =
            Vehicle.newBuilder()
                .setTripId("front-tram")
                .setServiceDate("2026-12-17")
                .setLine(line9)
                .setFrom(platform)
                .setTo(platform)
                .setPoint(platform)
                .setDep(200)
                .setNextSeq(4)
                .setOnward(Onward.newBuilder().setNextSeq(5).setTo(onwardStop).setDep(200).setArr(260))
                .setLive(LiveState.LIVE_STATE_OBSERVED)
                .build()
        val second =
            Vehicle.newBuilder()
                .setTripId("queued-tram")
                .setServiceDate("2026-12-17")
                .setLine(line6)
                .setFrom(platform)
                .setTo(platform)
                .setPoint(platform)
                .setDep(230)
                .setNextSeq(4)
                .setOnward(Onward.newBuilder().setNextSeq(5).setTo(onwardStop).setDep(230).setArr(290))
                .setLive(LiveState.LIVE_STATE_OBSERVED)
                .build()

        val drawing =
            VehicleDrawing(
                listOf(VehicleMotion(first, engineTime = 150), VehicleMotion(second, engineTime = 150)),
                received = 1_000L,
            )
        drawing.stepScene(null, 16.5, pxPerM, dp, true, null, 1_000L, 150.0)
        val proj = planarProjector(pxPerM)
        // Platform centre (320, 320) hits the first-departing tram; ~44 m behind hits the queued tram.
        assertEquals(
            "front-tram",
            drawing.hitAt(PointF(320f, 320f), dp, pxPerM, 16.5, 0.0, true, exact = true, project = proj)?.tripId,
        )
        assertEquals(
            "queued-tram",
            drawing
                .hitAt(PointF(320f - 44f * pxPerM, 320f), dp, pxPerM, 16.5, 0.0, true, exact = true, project = proj)
                ?.tripId,
        )
    }

    @Test
    fun reducedMotionShowsHonestUpdatesImmediatelyWithoutGlideAndPreservesRouteFollowAtOneHertz() {
        val dp = 2f
        val pxPerM = 1.24f
        val start = atMetres(-200.0, 0.0)
        val end = atMetres(200.0, 0.0)
        val line =
            Line.newBuilder().setMode(Mode.MODE_TRAM).setName("9").setCategory("T").setOperator("BERNMOBIL").build()
        val sharedLayout = FleetLayout()
        val proj = planarProjector(pxPerM)

        val v1 =
            Vehicle.newBuilder()
                .setTripId("honest-9")
                .setServiceDate("2026-12-17")
                .setLine(line)
                .setFrom(start)
                .setTo(end)
                .setDep(0)
                .setArr(100)
                .setNextSeq(2)
                .setFrac(0.20f)
                .setLive(LiveState.LIVE_STATE_OBSERVED)
                .build()
        val d1 =
            VehicleDrawing(listOf(VehicleMotion(v1, engineTime = 20, selected = true, receivedAt = 1_000L)), 1_000L)
        d1.attachLayout(sharedLayout)
        d1.stepScene(null, 16.0, pxPerM, dp, true, null, 1_000L, 20.0, reducedMotion = true)
        assertFalse("reduced motion must not request 30 fps animation", d1.animating)

        // New answer jumps to frac = 0.65 (+60 m east): reduced motion places directly at +60 m on swap without 3 s
        // glide.
        val v2 = v1.toBuilder().setFrac(0.65f).build()
        val d2 =
            VehicleDrawing(listOf(VehicleMotion(v2, engineTime = 20, selected = true, receivedAt = 1_033L)), 1_033L)
        d2.attachLayout(sharedLayout)
        d2.stepScene(null, 16.0, pxPerM, dp, true, null, 1_033L, 20.0, reducedMotion = true)
        val updatedX = 320f + 60f * pxPerM
        val staleX = 320f - 120f * pxPerM
        assertFalse(d2.animating)
        assertEquals(
            "honest-9",
            d2.hitAt(PointF(updatedX, 320f), dp, pxPerM, 16.0, 0.0, true, exact = true, project = proj)?.tripId,
        )
        assertNull(d2.hitAt(PointF(staleX, 320f), dp, pxPerM, 16.0, 0.0, true, exact = true, project = proj))

        // Mid-second tick (+400 ms) keeps geographic coordinate fixed; +1000 ms low-rate tick advances 4 m/s * 1 s = +4
        // m east.
        d2.stepScene(null, 16.0, pxPerM, dp, true, null, 1_433L, 20.4, reducedMotion = true)
        val midFollow = checkNotNull(d2.followPointAt(v2.key, ahead = 0.52, nowMs = 1_433L, engineNowS = 20.4))
        assertEquals(60.0, (midFollow.lonE7 / 1e7 - originLon) * kx, 0.5)

        d2.stepScene(null, 16.0, pxPerM, dp, true, null, 2_033L, 21.0, reducedMotion = true)
        val steppedFollow = checkNotNull(d2.followPointAt(v2.key, ahead = 0.52, nowMs = 2_033L, engineNowS = 21.0))
        assertEquals(64.0, (steppedFollow.lonE7 / 1e7 - originLon) * kx, 0.5)
    }

    @Test
    fun vehicleUpdateDelayBoundsRateByScreenSpeedAndStopsWhenIdleOrPaused() {
        // Paused or empty or off-screen: stop ticking completely.
        assertEquals(-1L, vehicleUpdateDelayMs(false, false, true, true, true, 15.0, 2f, -1L, false))
        assertEquals(-1L, vehicleUpdateDelayMs(true, false, false, false, false, 0.0, 2f, -1L, false))
        assertEquals(-1L, vehicleUpdateDelayMs(true, false, true, false, false, 15.0, 2f, 5_000L, false))
        assertEquals(-1L, vehicleUpdateDelayMs(true, false, true, true, false, 0.0, 2f, -1L, false))

        // Stationary vehicle with upcoming departure or dim event wakes only at that event (>= 1 s).
        assertEquals(12_000L, vehicleUpdateDelayMs(true, false, true, true, false, 0.0, 2f, 12_000L, false))
        assertEquals(1_000L, vehicleUpdateDelayMs(true, false, true, true, false, 0.0, 2f, 200L, false))

        // Moving vehicles scale delay to <= 1.5 px/step, capped at [33 ms .. 500 ms].
        assertEquals(MIN_VEHICLE_STEP_MS, vehicleUpdateDelayMs(true, false, true, true, true, 30.0, 4f, -1L, false))
        assertEquals(150L, vehicleUpdateDelayMs(true, false, true, true, true, 5.0, 2f, -1L, false))
        assertEquals(MAX_MOVING_STEP_MS, vehicleUpdateDelayMs(true, false, true, true, true, 0.5, 0.5f, -1L, false))

        // Reduced motion ticks at 1 Hz; active follow interpolation ticks at 30 Hz.
        assertEquals(REDUCED_MOTION_STEP_MS, vehicleUpdateDelayMs(true, true, true, true, true, 30.0, 4f, -1L, false))
        assertEquals(MIN_VEHICLE_STEP_MS, vehicleUpdateDelayMs(true, false, false, false, false, 0.0, 2f, -1L, true))
    }
}
