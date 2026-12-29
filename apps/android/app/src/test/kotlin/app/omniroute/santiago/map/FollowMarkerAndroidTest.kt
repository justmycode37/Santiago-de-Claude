package app.omniroute.santiago.map

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.PointF
import android.view.View
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityNodeProvider
import androidx.compose.ui.unit.dp
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.rendering.MarkerAtlas
import app.omniroute.santiago.tracking.FollowState
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Walk
import kante.v1.WalkPoint
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** Robolectric graphics + accessibility checks for Follow markers without loading MapLibre JNI. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class FollowMarkerAndroidTest {
    private val origin = coord(46.9560, 7.4480)

    @Before
    fun resetSprites() {
        FollowMarkerSprites.trim()
    }

    private fun journey(live: Boolean): Journey {
        val walk =
            Walk.newBuilder()
                .setFrom(WalkPoint.newBuilder().setName("Bern").setPos(origin))
                .setTo(WalkPoint.newBuilder().setName("Bern").setPos(coord(46.9565, 7.4480)))
                .build()
        val ride =
            RideLeg.newBuilder()
                .setTripId("ic81")
                .setServiceDate("2026-12-17")
                .setLine(
                    Line.newBuilder().setMode(Mode.MODE_RAIL).setCategory("IC").setName("IC 81").setOperator("SBB"),
                )
                .setHeadsign("Zürich HB")
                .setFrom(
                    StopCall.newBuilder()
                        .setSeq(1)
                        .setLive(live)
                        .setQuay(Quay.newBuilder().setStationName("Bern").setPos(origin)),
                )
                .setTo(
                    StopCall.newBuilder()
                        .setSeq(2)
                        .setLive(live)
                        .setQuay(Quay.newBuilder().setStationName("Zürich HB").setPos(coord(46.9700, 7.4600))),
                )
                .build()
        return Journey.newBuilder()
            .addLegs(Leg.newBuilder().setWalk(walk))
            .addLegs(Leg.newBuilder().setRide(ride))
            .build()
    }

    private fun frameFor(
        follow: FollowState?,
        dark: Boolean = false,
        reducedMotion: Boolean = true,
        onFollowVehicle: ((String) -> Unit)? = null,
    ): MapFrame =
        MapFrame(
            dark = dark,
            satellite = false,
            origin = null,
            destination = null,
            route = RouteInput(follow?.journey, null, dark, null, SignText()),
            userLocation = follow?.position,
            heading = follow?.bearing,
            vehicles = emptyList(),
            places = emptyList(),
            selectedPlace = null,
            platform = null,
            camera = null,
            topInset = 0.dp,
            bottomInset = 0.dp,
            trails = emptyList(),
            vehicleTime = null,
            rotateGestures = true,
            buildings = false,
            hiking = false,
            stations3d = false,
            relief = false,
            accuracy = follow?.accuracyM,
            error = "",
            onTap = {},
            onPlace = {},
            onVehicle = {},
            onViewport = { _, _ -> },
            onGesture = {},
            onFailure = {},
            onLongPress = {},
            onMapReady = {},
            onCameraChanged = { _, _, _, _ -> },
            onPlatform = { _, _ -> },
            onPinMove = null,
            onStationCredits = {},
            explorer = null,
            overlay = null,
            follow = follow,
            onFollowVehicle = onFollowVehicle,
            reducedMotion = reducedMotion,
        )

    @Test
    fun routeNowRendersFainterDotWithoutHeadingConeOrHaloUnlikeGpsDot() {
        val dp = 2f
        val atlas = MarkerAtlas(512)
        fun place(key: String, sprite: FollowMarkerSprites.Sprite) =
            atlas.slot(key) { Triple(sprite.bitmap, sprite.widthDp, sprite.heightDp) }
        val center: (DoubleArray, DoubleArray) -> Unit = { coords, out -> for (i in coords.indices) out[i] = 160.0 }

        // 1. `.route-now` (estimated position, no GPS): 18 dp diameter, 0.55 alpha, NO heading cone, NO 22 dp halo.
        val estimated =
            MarkerScene().apply {
                begin(origin.lon, origin.lat, dark = false, atlasGeneration = atlas.generation)
                estimated(
                    x(origin.lon),
                    y(origin.lat),
                    FollowMarkerConstants.ESTIMATED_ALPHA,
                    place("route-now", FollowMarkerSprites.routeNow(dp)),
                )
            }
        val estBmp = Bitmap.createBitmap(320, 320, Bitmap.Config.ARGB_8888)
        MarkerCanvas().draw(Canvas(estBmp), estimated, atlas, 16.0, 0.0, 0.0, dp, center)
        // Center is fainter blue (~0.55 alpha, not solid 255).
        val estCenterAlpha = Color.alpha(estBmp.getPixel(160, 160))
        assertTrue("expected ~0.55 alpha at center, got $estCenterAlpha", estCenterAlpha in 115..165)
        // 40 dp north (80 px up) must be completely empty (no heading cone).
        assertEquals("estimated dot must never draw a heading cone", 0, Color.alpha(estBmp.getPixel(160, 80)))
        // 18 dp east (36 px right) must be empty (no 22 dp GPS halo).
        assertEquals("estimated dot must never draw a GPS halo", 0, Color.alpha(estBmp.getPixel(196, 160)))

        // 2. Real GPS `.user-dot` with heading north: solid 255 center, visible heading cone north, visible halo.
        val fix =
            MarkerScene().apply {
                begin(origin.lon, origin.lat, dark = false, atlasGeneration = atlas.generation)
                gps(
                    x(origin.lon),
                    y(origin.lat),
                    1f,
                    accuracy = 30f,
                    heading = 0f,
                    dot = place("gps-dot", FollowMarkerSprites.gpsDot(dp)),
                    cone = place("gps-cone", FollowMarkerSprites.headingCone(dp)),
                )
            }
        val gpsBmp = Bitmap.createBitmap(320, 320, Bitmap.Config.ARGB_8888)
        MarkerCanvas().draw(Canvas(gpsBmp), fix, atlas, 16.0, 0.0, 0.0, dp, center)
        assertEquals(255, Color.alpha(gpsBmp.getPixel(160, 160)))
        assertTrue("GPS dot with heading must draw cone north", Color.alpha(gpsBmp.getPixel(160, 100)) > 20)
        assertTrue("GPS dot must draw outer halo", Color.alpha(gpsBmp.getPixel(196, 160)) > 20)
        // Turned east with the map turned east too, the cone still points up the screen.
        gpsBmp.eraseColor(0)
        MarkerCanvas()
            .draw(
                Canvas(gpsBmp),
                fix.apply {
                    gps(x(origin.lon), y(origin.lat), 1f, 0f, 90f, gpsSprite, gpsCone)
                },
                atlas,
                16.0,
                0.0,
                90.0,
                dp,
                center,
            )
        assertTrue(Color.alpha(gpsBmp.getPixel(160, 100)) > 20)
        assertEquals(0, Color.alpha(gpsBmp.getPixel(160, 262)))
    }

    @Test
    fun activeRideBadgeDrawsPillInLineColorDimsWhenTimetableOnlyAndSupportsTapAndTalkBack() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        val view = MapMarkers(context, scope, allowMeshes = false)
        view.layout(0, 0, 320, 320)
        var tappedMessage: String? = null

        // Timetable-only IC 81 ride without GPS: dimmed pill, clickable honesty toast, TalkBack node exposed.
        val rideState =
            FollowState(
                journey = journey(live = false),
                legIndex = 1,
                position = origin,
                bearing = 10f,
                gps = false,
                onBoard = true,
                vehicle = origin,
            )
        val rideFrame = frameFor(rideState, dark = false, reducedMotion = true) { tappedMessage = it }
        view.bind(rideFrame)
        view.stepFollowMarkersForTest(rideFrame, nowMs = 1_000L) {
            PointF(160f, 160f)
        }

        // The Follow layer shows the dimmed `.route-veh` pill at 0.55 alpha and no GPS dot or estimated dot.
        val ride = view.currentFollowScene
        assertTrue(ride.rideSprite >= 0)
        assertEquals(0.55f, ride.rideAlpha, 0.02f)
        assertTrue(ride.gpsSprite < 0 && ride.estimatedSprite < 0)
        assertEquals(origin.lon, ride.longitude(ride.rideX.toDouble()), 1e-6)
        assertEquals(origin.lat, ride.latitude(ride.rideY.toDouble()), 1e-6)

        // Accessible tap target (48 dp) triggers onFollowVehicle honesty callback.
        assertTrue(view.select(PointF(160f, 160f)))
        assertEquals("Timetable only", tappedMessage)

        // TalkBack node exposed ONLY for `.route-veh`, with localized label and click action.
        assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_YES, view.importantForAccessibility)
        val provider = view.accessibilityNodeProvider
        val host = checkNotNull(provider.createAccessibilityNodeInfo(AccessibilityNodeProvider.HOST_VIEW_ID))
        assertEquals(1, host.childCount)
        val node = checkNotNull(provider.createAccessibilityNodeInfo(MapMarkers.VIRTUAL_VEHICLE_ID))
        assertEquals("Train IC 81: Timetable only", node.contentDescription.toString())
        assertTrue(node.isClickable)
        tappedMessage = null
        assertTrue(provider.performAction(MapMarkers.VIRTUAL_VEHICLE_ID, AccessibilityNodeInfo.ACTION_CLICK, null))
        assertEquals("Timetable only", tappedMessage)

        // Switching to `.route-now` walk hides the accessibility overlay (aria-hidden parity) and emits `est` only.
        val walkState =
            FollowState(
                journey = journey(live = false),
                legIndex = 0,
                position = origin,
                bearing = 10f,
                gps = false,
            )
        val walkFrame = frameFor(walkState, dark = false, reducedMotion = true) { tappedMessage = it }
        view.bind(walkFrame)
        view.stepFollowMarkersForTest(walkFrame, nowMs = 2_000L) {
            PointF(160f, 160f)
        }
        val walk = view.currentFollowScene
        assertTrue(walk.estimatedSprite >= 0)
        assertTrue(walk.rideSprite < 0 && walk.gpsSprite < 0)
        assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO, view.importantForAccessibility)
        assertNull(provider.createAccessibilityNodeInfo(MapMarkers.VIRTUAL_VEHICLE_ID))
        assertFalse(view.select(PointF(160f, 160f)))
    }

    @Test
    fun followPillsShareOnlyMatchingStylesAndDensityBuckets() {
        val key = FollowMarkerSprites.PillKey(VehicleGlyph.TRAM, Color.RED, Color.WHITE, "9", dark = false)
        val pill = FollowMarkerSprites.routeVehicle(key, 2f)
        assertSame(pill, FollowMarkerSprites.routeVehicle(key.copy(), 2.1f))
        assertNotSame(pill, FollowMarkerSprites.routeVehicle(key.copy(dark = true), 2f))
        assertNotSame(pill, FollowMarkerSprites.routeVehicle(key.copy(glyph = VehicleGlyph.BUS), 2f))
        assertEquals(480, FollowMarkerSprites.routeVehicle(key, 3f).bitmap.density)
        assertNotSame(pill, FollowMarkerSprites.routeVehicle(key, 2f))
    }

    @Test
    fun followSpritesAreRasterizedForTheScreensDensity() {
        assertTrue(FollowMarkerSprites.gpsDot(2f).bitmap.density >= 320)
        assertTrue(FollowMarkerSprites.headingCone(2f).bitmap.density >= 320)
        assertTrue(FollowMarkerSprites.routeNow(2f).bitmap.density >= 320)
        assertTrue(FollowMarkerSprites.tripPin(start = true, dark = true, density = 2f).bitmap.density >= 320)
    }
}
