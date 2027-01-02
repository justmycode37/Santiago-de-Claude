package app.omniroute.santiago.map

import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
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
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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

    @Test
    fun theMapIsToldApartWhatIsEstimatedAndWhatIsMeasured() {
        fun snapshot(follow: FollowState): JSONObject {
            val rendered = FollowMarkerController()
            rendered.bind(
                follow = follow,
                userLocation = follow.position,
                heading = 10f,
                accuracy = follow.accuracyM,
                hasRide = false,
                reducedMotion = true,
                nowMs = 0L,
            )
            return JSONObject(rendered.sample(1_000L).told())
        }
        val walk = FollowState(journey = journey(live = false), legIndex = 0, position = origin, gps = false)
        val estimated = snapshot(walk)
        assertFalse(estimated.has("gps"))
        assertEquals(0.55, estimated.getJSONObject("estimated").getDouble("alpha"), 0.01)

        val measured = snapshot(walk.copy(gps = true, accuracyM = 30f))
        assertFalse(measured.has("estimated"))
        val gps = measured.getJSONObject("gps")
        assertEquals(1.0, gps.getDouble("alpha"), 0.01)
        assertEquals(30.0, gps.getDouble("accuracy"), 0.01)
        assertEquals(10.0, gps.getDouble("heading"), 0.01)
        assertEquals(origin.lat, gps.getJSONArray("at").getDouble(0), 1e-6)
    }
}
