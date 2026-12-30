package app.omniroute.santiago.map

import android.content.Context
import android.graphics.PointF
import android.view.View
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityNodeProvider
import androidx.compose.ui.unit.dp
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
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
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** What the map is told about the Follow markers, and their touch and TalkBack target. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class FollowMarkerAndroidTest {
    @get:org.junit.Rule val sharedRules = SharedRules.use()

    private val origin = coord(46.9560, 7.4480)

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
    fun theMapIsToldApartWhatIsEstimatedAndWhatIsMeasured() {
        fun snapshot(follow: FollowState): JSONObject {
            val rendered = FollowMarkerController()
            rendered.bind(
                follow = follow,
                userLocation = follow.position,
                heading = follow.bearing,
                accuracy = follow.accuracyM,
                drawnFleetKeys = emptySet(),
                reducedMotion = true,
                text = FollowMarkerText(),
                nowMs = 0L,
            )
            return JSONObject(rendered.sample(1_000L).mapSnapshot(null))
        }
        val walk =
            FollowState(journey = journey(live = false), legIndex = 0, position = origin, bearing = 10f, gps = false)
        val estimated = snapshot(walk)
        assertFalse(estimated.has("gps"))
        assertEquals(0.55, estimated.getJSONObject("estimated").getDouble("alpha"), 0.01)
        assertEquals(0, estimated.getJSONArray("rows").length())

        val measured = snapshot(walk.copy(gps = true, accuracyM = 30f))
        assertFalse(measured.has("estimated"))
        val gps = measured.getJSONObject("gps")
        assertEquals(1.0, gps.getDouble("alpha"), 0.01)
        assertEquals(30.0, gps.getDouble("accuracy"), 0.01)
        assertEquals(10.0, gps.getDouble("heading"), 0.01)
        assertEquals(origin.lat, gps.getJSONArray("at").getDouble(0), 1e-6)
    }

    @Test
    fun activeRideBadgeDrawsPillInLineColorDimsWhenTimetableOnlyAndSupportsTapAndTalkBack() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        var told = JSONObject()
        val dp = context.resources.displayMetrics.density
        val view =
            MapMarkers(
                context,
                scope,
                update = { channel, json -> if (channel == "follow") told = JSONObject(json) },
                // The map answers with the badge's box in logical pixels.
                hit = { _, _, _ ->
                    val badge = JSONArray(listOf(140 / dp, 147 / dp, 180 / dp, 173 / dp))
                    val rows = told.optJSONArray("rows")
                    if (rows == null || rows.length() == 0) "[]"
                    else JSONArray().put(JSONObject().put("id", "ride").put("badge", badge)).toString()
                },
            )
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
        view.stepFollowMarkersForTest(rideFrame, nowMs = 1_000L)

        // The Follow layer shows the dimmed `.route-veh` pill at 0.55 alpha and no GPS dot or estimated dot.
        val ride = told.getJSONArray("rows").getJSONObject(0)
        assertEquals(0.55, ride.getDouble("strength"), 0.02)
        assertFalse(told.has("gps") || told.has("estimated"))
        assertEquals(origin.lat, ride.getJSONArray("at").getDouble(0), 1e-6)
        assertEquals(origin.lon, ride.getJSONArray("at").getDouble(1), 1e-6)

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
        view.stepFollowMarkersForTest(walkFrame, nowMs = 2_000L)
        assertTrue(told.has("estimated"))
        assertFalse(told.has("gps"))
        assertEquals(0, told.getJSONArray("rows").length())
        assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO, view.importantForAccessibility)
        assertNull(provider.createAccessibilityNodeInfo(MapMarkers.VIRTUAL_VEHICLE_ID))
        assertFalse(view.select(PointF(160f, 160f)))
    }
}
