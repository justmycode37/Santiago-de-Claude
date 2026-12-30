package app.omniroute.santiago.map

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.storage.metres
import app.omniroute.santiago.tracking.FollowState
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Walk
import kante.v1.WalkPoint
import kotlin.math.pow
import kotlin.math.roundToLong
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FollowMarkerTest {
    @get:org.junit.Rule val sharedRules = app.omniroute.santiago.kante.SharedRules.use()

    private val walkA = coord(46.9480, 7.4380)
    private val walkB = coord(46.9488, 7.4391)
    private val railA = coord(46.9488, 7.4391)
    private val railMid = coord(46.9560, 7.4480)
    private val railB = coord(46.9630, 7.4560)
    private val ride2A = coord(46.9630, 7.4560)
    private val ride2B = coord(46.9700, 7.4700)

    private fun encode(points: List<Coord>, precision: Int = 7): String {
        val factor = 10.0.pow(precision.toDouble())
        val sb = StringBuilder()
        var prevLat = 0L
        var prevLon = 0L
        fun put(value: Long) {
            var v = if (value < 0) (value shl 1).inv() else value shl 1
            while (v >= 0x20) {
                sb.append(((0x20 or (v and 0x1f).toInt()) + 63).toChar())
                v = v shr 5
            }
            sb.append((v + 63).toInt().toChar())
        }
        for (p in points) {
            val la = (p.lat * factor).roundToLong()
            val lo = (p.lon * factor).roundToLong()
            put(la - prevLat)
            put(lo - prevLon)
            prevLat = la
            prevLon = lo
        }
        return sb.toString()
    }

    private fun stop(seq: Int, name: String, at: Coord, live: Boolean): StopCall =
        StopCall.newBuilder()
            .setSeq(seq)
            .setLive(live)
            .setQuay(Quay.newBuilder().setStationName(name).setPos(at))
            .build()

    private fun sampleJourney(live: Boolean = true, curvedRide: Boolean = false): Journey {
        val walk =
            Walk.newBuilder()
                .setFrom(WalkPoint.newBuilder().setName("Start").setPos(walkA))
                .setTo(WalkPoint.newBuilder().setName("Bern").setPos(walkB))
                .setGeometry(encode(listOf(walkA, walkB)))
                .build()
        val ridePoints =
            if (curvedRide) {
                // Distinct 90-degree bend to verify polyline-constrained glide stays on the track.
                listOf(coord(46.9500, 7.4400), coord(46.9500, 7.4440), coord(46.9530, 7.4440))
            } else {
                listOf(railA, railMid, railB)
            }
        val ride1 =
            RideLeg.newBuilder()
                .setTripId("ic81")
                .setServiceDate("2026-12-17")
                .setLine(
                    Line.newBuilder().setMode(Mode.MODE_RAIL).setCategory("IC").setName("IC 81").setOperator("SBB"),
                )
                .setHeadsign("Zürich HB")
                .setFrom(stop(1, "Bern", ridePoints.first(), live))
                .setTo(stop(2, "Zürich HB", ridePoints.last(), live))
                .setPath(encode(ridePoints))
                .build()
        val ride2 =
            RideLeg.newBuilder()
                .setTripId("s3")
                .setServiceDate("2026-12-17")
                .setLine(Line.newBuilder().setMode(Mode.MODE_RAIL).setCategory("S").setName("S3").setOperator("SBB"))
                .setHeadsign("Biel/Bienne")
                .setFrom(stop(1, "Zürich HB", ride2A, live))
                .setTo(stop(2, "Biel/Bienne", ride2B, live))
                .setPath(encode(listOf(ride2A, ride2B)))
                .build()
        return Journey.newBuilder()
            .addLegs(Leg.newBuilder().setWalk(walk))
            .addLegs(Leg.newBuilder().setRide(ride1))
            .addLegs(Leg.newBuilder().setRide(ride2))
            .build()
    }

    @Test
    fun outsideFollowPreservesExistingGpsDotBehavior() {
        val plan =
            resolveFollowMarkers(
                follow = null,
                userLocation = walkA,
                heading = 42f,
                accuracy = 15f,
                drawnFleetKeys = emptySet(),
            )
        assertNotNull(plan.gpsDot)
        assertEquals(walkA, plan.gpsDot!!.coord)
        assertEquals(42f, plan.gpsDot.heading)
        assertEquals(15f, plan.gpsDot.accuracyM)
        assertFalse(plan.gpsDot.smooth)
        assertNull(plan.estimatedDot)
        assertNull(plan.rideVehicle)
    }

    @Test
    fun probe11NoGpsActiveRideShowsLineBadgeWithoutGpsDotOrHeadingCone() {
        val journey = sampleJourney(live = true)
        val state =
            FollowState(
                journey = journey,
                legIndex = 1,
                position = railMid,
                bearing = 12f,
                gps = false,
                accuracyM = null,
                onBoard = true,
                vehicle = railMid,
                liveAtMs = 1_000_000L,
                liveStale = false,
                offline = false,
            )
        // Even if a caller passes the timetable position/bearing in userLocation/heading, no GPS dot is shown.
        val plan =
            resolveFollowMarkers(
                follow = state,
                userLocation = railMid,
                heading = 12f,
                accuracy = null,
                drawnFleetKeys = emptySet(),
            )
        assertNull("must not draw solid GPS dot without GPS", plan.gpsDot)
        assertNull("must not draw .route-now over an active ride", plan.estimatedDot)
        val veh = checkNotNull(plan.rideVehicle)
        assertEquals("IC 81", veh.label)
        assertEquals(VehicleGlyph.RAIL, veh.glyph)
        assertFalse("live ride badge should not be dimmed", veh.dim)
        assertEquals(FollowVehicleHonesty.LIVE, veh.honesty)
        assertEquals("Train IC 81", veh.accessibilityLabel)
        assertEquals("", veh.tapMessage)
    }

    @Test
    fun activeRideSuppressedWhenLiveFleetAlreadyDrawsSameTrip() {
        val journey = sampleJourney(live = true)
        val state =
            FollowState(
                journey = journey,
                legIndex = 1,
                position = railMid,
                bearing = 12f,
                gps = false,
                accuracyM = null,
                onBoard = true,
                vehicle = railMid,
                liveAtMs = 1_000_000L,
            )
        val plan =
            resolveFollowMarkers(
                follow = state,
                userLocation = null,
                heading = null,
                accuracy = null,
                drawnFleetKeys = setOf(VehicleKey("ic81", "2026-12-17")),
            )
        assertNull(plan.gpsDot)
        assertNull("must not duplicate live-fleet vehicle", plan.rideVehicle)
        assertNull("live fleet already represents the active ride", plan.estimatedDot)
    }

    @Test
    fun timetableOnlyAndPausedRideBadgesDimAndExplainHonesty() {
        val timetableState =
            FollowState(
                journey = sampleJourney(live = false),
                legIndex = 1,
                position = railMid,
                bearing = null,
                gps = false,
                onBoard = true,
                vehicle = railMid,
            )
        val timetableVeh =
            checkNotNull(
                resolveFollowMarkers(timetableState, null, null, null, emptySet()).rideVehicle,
            )
        assertTrue(timetableVeh.dim)
        assertEquals(FollowVehicleHonesty.TIMETABLE_ONLY, timetableVeh.honesty)
        assertEquals("Timetable only", timetableVeh.tapMessage)
        assertEquals("Train IC 81: Timetable only", timetableVeh.accessibilityLabel)

        val pausedState =
            FollowState(
                journey = sampleJourney(live = true),
                legIndex = 1,
                position = railMid,
                bearing = null,
                gps = false,
                onBoard = true,
                vehicle = railMid,
                liveAtMs = 1_000L,
                liveStale = true,
            )
        val pausedVeh =
            checkNotNull(
                resolveFollowMarkers(pausedState, null, null, null, emptySet()).rideVehicle,
            )
        assertTrue(pausedVeh.dim)
        assertEquals(FollowVehicleHonesty.PAUSED, pausedVeh.honesty)
        assertEquals("Live updates paused", pausedVeh.tapMessage)
        assertEquals("Train IC 81: Live updates paused", pausedVeh.accessibilityLabel)
    }

    @Test
    fun noGpsWalkShowsFainterRouteNowAndHidesWhenUpcomingOrArrived() {
        val journey = sampleJourney(live = true)
        val walking =
            FollowState(
                journey = journey,
                legIndex = 0,
                position = walkA,
                bearing = 90f,
                gps = false,
                accuracyM = null,
                upcoming = false,
                arrived = false,
            )
        val plan = resolveFollowMarkers(walking, walkA, 90f, null, emptySet())
        assertNull(plan.gpsDot)
        assertNull(plan.rideVehicle)
        assertEquals(walkA, checkNotNull(plan.estimatedDot).coord)

        val upcomingPlan = resolveFollowMarkers(walking.copy(upcoming = true), null, null, null, emptySet())
        assertNull(upcomingPlan.estimatedDot)

        val arrivedPlan = resolveFollowMarkers(walking.copy(arrived = true), null, null, null, emptySet())
        assertNull(arrivedPlan.estimatedDot)
    }

    @Test
    fun gpsOnBoardUsesSolidBlueDotAndSuppressesRideBadge() {
        val journey = sampleJourney(live = true)
        val state =
            FollowState(
                journey = journey,
                legIndex = 1,
                position = railMid,
                bearing = 45f,
                gps = true,
                accuracyM = 12f,
                onBoard = true,
                vehicle = railMid,
            )
        val plan = resolveFollowMarkers(state, railMid, 45f, 12f, emptySet())
        val gps = checkNotNull(plan.gpsDot)
        assertEquals(railMid, gps.coord)
        assertEquals(12f, gps.accuracyM)
        assertEquals(45f, gps.heading)
        assertNull("GPS on board is the vehicle; suppress duplicate .route-veh", plan.rideVehicle)
        assertNull(plan.estimatedDot)
    }

    @Test
    fun gpsOffRouteOrWalkingWithRunningRideShowsBothGpsDotAndRideBadge() {
        val journey = sampleJourney(live = true)
        val offRoute =
            FollowState(
                journey = journey,
                legIndex = 1,
                position = walkA,
                bearing = null,
                gps = false,
                accuracyM = 20f,
                offRoute = true,
                vehicle = railMid,
            )
        val plan = resolveFollowMarkers(offRoute, walkA, 180f, 20f, emptySet())
        assertEquals(walkA, checkNotNull(plan.gpsDot).coord)
        assertEquals(railMid, checkNotNull(plan.rideVehicle).coord)
        assertNull(plan.estimatedDot)
    }

    @Test
    fun smoothMotionFollowsCurvedTrackWithoutJumpingAcrossLegsOrReversing() {
        val journey = sampleJourney(live = true, curvedRide = true)
        val controller = FollowMarkerController()
        val start = coord(46.9500, 7.4405)
        val aroundCorner = coord(46.9522, 7.4440)
        val state1 =
            FollowState(
                journey = journey,
                legIndex = 1,
                position = start,
                bearing = null,
                gps = false,
                onBoard = true,
                vehicle = start,
                liveAtMs = 100L,
            )
        controller.bind(state1, null, null, null, emptySet(), reducedMotion = false, FollowMarkerText(), nowMs = 1_000L)
        val s1 = controller.sample(1_250L)
        assertEquals(start, s1.vehicleCoord)
        assertEquals(1f, s1.vehicleAlpha, 1e-3f)

        // Advance along the curved L-track: midpoint should stay near the corner on the track, not cut diagonally.
        val state2 = state1.copy(position = aroundCorner, vehicle = aroundCorner)
        controller.bind(state2, null, null, null, emptySet(), reducedMotion = false, FollowMarkerText(), nowMs = 3_000L)
        assertTrue(controller.animating)
        val mid = checkNotNull(controller.sample(4_000L).vehicleCoord)
        val corner = coord(46.9500, 7.4440)
        val chordMid = coord((start.lat + aroundCorner.lat) / 2, (start.lon + aroundCorner.lon) / 2)
        assertTrue(
            "midpoint should follow the L-shaped track closer to corner than straight chord",
            metres(mid, corner) < metres(mid, chordMid),
        )

        // Repeated identical bind must not reset the active glide.
        controller.bind(state2, null, null, null, emptySet(), reducedMotion = false, FollowMarkerText(), nowMs = 4_050L)
        val afterRepeated = checkNotNull(controller.sample(4_500L).vehicleCoord)
        assertTrue(metres(afterRepeated, aroundCorner) < metres(mid, aroundCorner))

        // Settle at target.
        val settled = controller.sample(5_200L)
        assertEquals(aroundCorner.lat, settled.vehicleCoord!!.lat, 1e-5)
        assertEquals(aroundCorner.lon, settled.vehicleCoord.lon, 1e-5)
        assertFalse(settled.animating)

        // Small backward delay correction on the same ride leg holds position instead of sliding backwards.
        val slightlyBehind = coord(46.9512, 7.4440)
        controller.bind(
            state2.copy(position = slightlyBehind, vehicle = slightlyBehind),
            null,
            null,
            null,
            emptySet(),
            reducedMotion = false,
            FollowMarkerText(),
            nowMs = 6_000L,
        )
        val held = checkNotNull(controller.sample(6_500L).vehicleCoord)
        assertTrue(metres(held, aroundCorner) < 2.0)

        // Switching to leg 2 snaps immediately with no cross-leg glide.
        val leg2State =
            FollowState(
                journey = journey,
                legIndex = 2,
                position = ride2B,
                bearing = null,
                gps = false,
                onBoard = true,
                vehicle = ride2B,
                liveAtMs = 100L,
            )
        controller.bind(
            leg2State,
            null,
            null,
            null,
            emptySet(),
            reducedMotion = false,
            FollowMarkerText(),
            nowMs = 7_000L,
        )
        val snapped = controller.sample(7_000L)
        assertEquals(ride2B, snapped.vehicleCoord)
        assertFalse("leg change must snap immediately without gliding across legs", snapped.animating)
    }

    @Test
    fun reducedMotionSnapsPositionHeadingAndFadeImmediatelyWithZeroAnimationFrames() {
        val journey = sampleJourney(live = true)
        val controller = FollowMarkerController()
        val s1 =
            FollowState(
                journey = journey,
                legIndex = 0,
                position = walkA,
                bearing = null,
                gps = true,
                accuracyM = 10f,
            )
        controller.bind(s1, walkA, 350f, 10f, emptySet(), reducedMotion = true, FollowMarkerText(), nowMs = 1_000L)
        val r1 = controller.sample(1_000L)
        assertEquals(1f, r1.gpsAlpha, 1e-3f)
        assertEquals(walkA, r1.gpsCoord)
        assertEquals(350f, r1.gpsHeading!!, 1e-3f)
        assertFalse(r1.animating)

        // Update position and heading across 360 -> 10: still snaps immediately under reduced motion.
        val s2 = s1.copy(position = walkB)
        controller.bind(s2, walkB, 10f, 10f, emptySet(), reducedMotion = true, FollowMarkerText(), nowMs = 2_000L)
        val r2 = controller.sample(2_000L)
        assertEquals(walkB, r2.gpsCoord)
        assertEquals(10f, r2.gpsHeading!!, 1e-3f)
        assertFalse(r2.animating)

        // Dropping GPS switches immediately to .route-now at 0.55 alpha with no GPS ghost and no animation.
        val noGps = s2.copy(gps = false, accuracyM = null)
        controller.bind(noGps, null, null, null, emptySet(), reducedMotion = true, FollowMarkerText(), nowMs = 3_000L)
        val r3 = controller.sample(3_000L)
        assertNull(r3.gpsCoord)
        assertEquals(0f, r3.gpsAlpha, 1e-3f)
        assertEquals(walkB, r3.estimatedCoord)
        assertEquals(FollowMarkerConstants.ESTIMATED_ALPHA, r3.estimatedAlpha, 1e-3f)
        assertFalse(r3.animating)
    }

    @Test
    fun headingMotionWrapsShortestWayAcrossNorthAndFadesCrossChannelCleanly() {
        val heading = AngleMotion(durationMs = 200L)
        heading.update(350f, smooth = true, reducedMotion = false, nowMs = 1_000L)
        heading.update(10f, smooth = true, reducedMotion = false, nowMs = 1_000L)
        assertTrue(heading.animating)
        val mid = checkNotNull(heading.sample(1_040L))
        // Should pass clockwise through 350 -> 359 -> 0 -> 10, never counterclockwise through 180.
        assertTrue("expected clockwise wrap near north, got $mid", mid > 349f || mid < 11f)
        assertEquals(10f, checkNotNull(heading.sample(1_250L)), 0.01f)
        assertFalse(heading.animating)

        // Dropping GPS with motion enabled fades out GPS at old spot while .route-now fades in at timetable spot.
        val journey = sampleJourney(live = true)
        val controller = FollowMarkerController()
        val withGps =
            FollowState(journey = journey, legIndex = 0, position = walkA, bearing = null, gps = true, accuracyM = 12f)
        controller.bind(withGps, walkA, 90f, 12f, emptySet(), reducedMotion = false, FollowMarkerText(), nowMs = 1_000L)
        controller.sample(1_300L)

        val noGps = withGps.copy(position = walkB, gps = false, accuracyM = null)
        controller.bind(noGps, null, null, null, emptySet(), reducedMotion = false, FollowMarkerText(), nowMs = 2_000L)
        val midFade = controller.sample(2_110L)
        assertTrue("GPS dot fades out in place", midFade.gpsAlpha in 0.1f..0.9f)
        assertEquals("GPS dot must not slide toward timetable position while fading out", walkA, midFade.gpsCoord)
        assertTrue(".route-now fades in at timetable position", midFade.estimatedAlpha in 0.05f..0.5f)
        assertEquals(walkB, midFade.estimatedCoord)

        val doneFade = controller.sample(2_300L)
        assertNull(doneFade.gpsCoord)
        assertEquals(FollowMarkerConstants.ESTIMATED_ALPHA, doneFade.estimatedAlpha, 1e-3f)
        assertFalse(doneFade.animating)
    }
}
