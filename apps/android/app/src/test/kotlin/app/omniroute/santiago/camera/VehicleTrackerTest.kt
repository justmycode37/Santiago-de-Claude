package app.omniroute.santiago.camera

import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import kante.v1.Due
import kante.v1.DueResponse
import kante.v1.DueState
import kante.v1.IdentifyCandidate
import kante.v1.IdentifyResponse
import kante.v1.IdentifyResult
import kante.v1.Line
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.StopCall
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

internal fun published(line: String, destination: String, id: String) =
    Due.newBuilder()
        .setLine(Line.newBuilder().setName(line))
        .setHeadsign(destination)
        .setServiceDate("2026-12-16")
        .setTripId(id)
        .setPickup(true)
        .setDep(5000)
        .setServesTo(true)
        .build()

internal fun planned(run: Due) =
    RideLeg.newBuilder()
        .setLine(run.line)
        .setHeadsign(run.headsign)
        .setServiceDate(run.serviceDate)
        .setTripId(run.tripId)
        .build()

/** Whether one may get on what shows the same as the ride one waits for. */
internal fun DepartureBoard.canBoard() = Sight().use { Displays(this, it).canBoard }

class VehicleTrackerTest {
    @get:Rule val rules = SharedRules.use()

    private val own = published("10", "Ostermundigen, Rüti", "a")
    private val other = published("9", "Wabern, Tram-Endstation", "b")
    private val ride = planned(own)
    private val display = Display("10", "Ostermundigen, Rüti")
    private val vehicle = Detection(ViewBox(.1f, .1f, .7f, .65f), .92f)
    private val sign = Reading("10 Rüti", .98f, ViewBox(.2f, .15f, .49f, .2f))

    private fun board(
        runs: List<Due> = listOf(own, other),
        complete: Boolean = true,
        truncated: Boolean = false,
        at: Long = 0,
    ) =
        DepartureBoard(
            DueResponse.newBuilder().setComplete(complete).setTruncated(truncated).addAllDue(runs).build(),
            at,
            ride,
        )

    private fun VehicleTracker.frame(
        at: Long,
        board: DepartureBoard,
        text: Reading? = sign,
        heading: Float = 0f,
        detection: Detection = vehicle,
    ): Verdict? {
        detect(at, heading, listOf(detection), board)
        read(ViewBox.Full, listOfNotNull(text))
        return labels(at).singleOrNull()?.verdict
    }

    @Test
    fun theSameDisplayIsKnownHoweverTheTimetableWritesIt() {
        assertTrue(Display("Tram 9", "Bern Wankdorf, Bahnhof").looksLike(Display("9", "Wankdorf Bhf")))
        assertTrue(Display("Bus 10", "Ostermundigen, Rüti").looksLike(Display("10", "Ruti")))
        assertFalse(Display("10", "Bern, Bahnhof").looksLike(Display("10", "Zürich, Bahnhof")))
        assertFalse(Display("", "").looksLike(Display("", "")))
    }

    @Test
    fun withoutTheSharedRulesNothingIsNamed() {
        Rules.forTests = { null }
        try {
            val tracker = VehicleTracker()
            repeat(3) { assertNull(tracker.frame(100L + it * 500, board())) }
            assertFalse(board().canBoard())
            assertFalse(display.looksLike(display))
        } finally {
            SharedRules.use()
        }
    }

    @Test
    fun singleStrongOwnReadRequiresFreshCompleteBoardAndSafeTwins() {
        val tracker = VehicleTracker()
        val live = board()
        assertEquals(Verdict.YOURS, tracker.frame(10, live))
        assertFalse(board(complete = false).canBoard())
        assertFalse(board(truncated = true).canBoard())
        assertEquals(Verdict.DISPLAY, tracker.frame(500, board(complete = false)))
        assertEquals(Verdict.DISPLAY, tracker.frame(40_001, live))
        val departed =
            own.toBuilder().setTripId("another").setServesTo(false).setState(DueState.DUE_STATE_DEPARTED).build()
        assertFalse(board(listOf(own, departed)).canBoard())
        assertFalse(
            board(listOf(own, departed.toBuilder().setServesTo(true).setPickup(false).build())).canBoard(),
        )
        assertFalse(board(listOf(own.toBuilder().clearDep().build())).canBoard())
        assertTrue(board(listOf(own.toBuilder().clearServesTo().build())).canBoard())
        assertFalse(board(listOf(own.toBuilder().setServesTo(false).build())).canBoard())
        assertFalse(
            board(listOf(own.toBuilder().setServiceDate("2026-12-17").clearServesTo().build())).canBoard(),
        )
        assertTrue(board(listOf(own, departed.toBuilder().setCancelled(true).build())).canBoard())
    }

    @Test
    fun wrongOrOutOfServiceNeedsTwoDifferentCameraPictures() {
        val b = board()
        val t = VehicleTracker()
        val wrong = sign.copy(text = "9 Wabern")
        assertEquals(Verdict.DISPLAY, t.frame(100, b, wrong))
        assertEquals(Verdict.DISPLAY, t.frame(180, b, wrong))
        assertEquals(Verdict.OTHER, t.frame(600, b, wrong))
        t.reset()
        val closed = sign.copy(text = "Hors service")
        assertNull(t.frame(1_000, b, closed))
        assertEquals(Verdict.CLOSED, t.frame(1_500, b, closed))
        t.reset()
        val unlisted = sign.copy(text = "7 Detrina")
        repeat(3) { assertEquals(Verdict.DISPLAY, t.frame(2_000L + it * 300, b, unlisted)) }
    }

    @Test
    fun theOwnLineThatEndsOnTheWayIsNotYoursAfterTwoPictures() {
        val stop = StopCall.newBuilder().setQuay(Quay.newBuilder().setStationName("Bern, Zytglogge"))
        val b = DepartureBoard(board().response, 0, ride.toBuilder().addIntermediate(stop).build())
        val t = VehicleTracker()
        val short = sign.copy(text = "10 Zytglogge")
        assertNull(t.frame(100, b, short))
        assertEquals(Verdict.SHORT_TURN, t.frame(600, b, short))
        assertEquals("10 → Bern, Zytglogge", t.labels(600).single().names.single().title)
    }

    @Test
    fun withNothingElseToCompareWithItTakesThreePictures() {
        val t = VehicleTracker()
        val b = board(listOf(own))
        assertEquals(Verdict.DISPLAY, t.frame(100, b))
        assertEquals(Verdict.DISPLAY, t.frame(400, b))
        assertEquals(Verdict.DISPLAY, t.frame(700, b))
        assertEquals(Verdict.YOURS, t.frame(1_000, b))
        // A new board that says the same takes nothing back, one with a rival is looked at again.
        assertEquals(Verdict.YOURS, t.frame(1_300, board(listOf(own)), null))
        assertEquals(Verdict.YOURS, t.frame(1_600, board(), null))
        t.reset()
        assertEquals(Verdict.DISPLAY, t.frame(2_000, b))
        assertEquals(Verdict.DISPLAY, t.frame(2_300, b))
    }

    @Test
    fun aLineThatDoesNotLeaveHereTakesTheAnswerBackButIsNotWrong() {
        val t = VehicleTracker()
        val b = board()
        val unlisted = sign.copy(text = "7 Detrina")
        assertEquals(Verdict.YOURS, t.frame(100, b))
        assertEquals(Verdict.YOURS, t.frame(600, b))
        assertNull(t.frame(1_100, b, unlisted))
        assertEquals(Verdict.YOURS, t.frame(1_600, b))
        assertNull(t.frame(2_100, b, unlisted))
        assertNull(t.frame(2_600, b, unlisted))
        repeat(3) { assertEquals(Verdict.DISPLAY, t.frame(3_100L + it * 500, b, unlisted)) }
        assertTrue(t.labels(4_100).single().names.isEmpty())
    }

    @Test
    fun aWeakAnswerIsTakenBackByAnotherLineToo() {
        val t = VehicleTracker()
        val b = board()
        val unlisted = sign.copy(text = "11 Wankdorf")
        // (what is not on the board says nothing about a vehicle nothing was read on yet)
        assertEquals(Verdict.DISPLAY, t.frame(100, b, unlisted))
        assertEquals(Verdict.YOURS, t.frame(600, b, sign.copy(text = "Rüti")))
        assertTrue(t.labels(600).single().confidence < .8f)
        assertNull(t.frame(1_100, b, unlisted))
        repeat(3) { assertNotEquals(Verdict.YOURS, t.frame(1_600L + it * 500, b, unlisted)) }
        assertTrue(t.labels(2_600).single().names.isEmpty())
    }

    @Test
    fun twoDisplaysInOneBoxBelongToNobody() {
        val t = VehicleTracker()
        val b = board()
        val left = sign.copy(box = ViewBox(.12f, .15f, .3f, .2f))
        val right = sign.copy(text = "9 Wabern", box = ViewBox(.45f, .15f, .65f, .2f))
        repeat(3) {
            val at = 100L + it * 500
            t.detect(at, 0f, listOf(vehicle), b)
            t.read(ViewBox.Full, listOf(left, right))
            assertTrue(t.labels(at).isEmpty())
        }
    }

    @Test
    fun crossingLossAndFastPanRevokeEvidenceAndTwinsNeverBothTurnGreen() {
        val t = VehicleTracker()
        val b = board()
        assertEquals(Verdict.YOURS, t.frame(100, b))
        assertEquals(Verdict.YOURS, t.frame(500, b, null, 359f))
        assertNull(t.frame(800, b, null, 44f))
        assertEquals(Verdict.YOURS, t.frame(1_100, b, heading = 44f))
        t.detect(1_500, 44f, emptyList(), b)
        assertNull(t.frame(1_800, b, null, 44f))
        val overlap = Detection(ViewBox(.15f, .11f, .8f, .7f), .87f)
        t.detect(2_000, 44f, listOf(vehicle, overlap), b)
        t.read(ViewBox.Full, listOf(sign))
        assertTrue(t.labels(2_000).isEmpty())
        t.reset()
        val right = Detection(ViewBox(.71f, .1f, .99f, .7f), .87f)
        t.detect(3_000, 0f, listOf(vehicle, right), b)
        t.read(ViewBox.Full, listOf(sign, sign.copy(box = ViewBox(.75f, .13f, .95f, .21f))))
        assertEquals(listOf(Verdict.DISPLAY, Verdict.DISPLAY), t.labels(3_000).map { it.verdict })
    }

    @Test
    fun aCredibleContradictionHidesAndThenReplacesRememberedText() {
        val b = board()
        val tracker = VehicleTracker()
        val wrong = sign.copy(text = "9 Wabern")
        assertEquals(Verdict.YOURS, tracker.frame(100, b))
        assertEquals(Verdict.YOURS, tracker.frame(500, b))
        assertNull(tracker.frame(1_000, b, wrong))
        // The second contradiction discards the old identity. The new label needs its own pictures.
        assertNull(tracker.frame(1_500, b, wrong))
        assertEquals(Verdict.DISPLAY, tracker.frame(1_900, b, wrong))
        assertEquals(Verdict.OTHER, tracker.frame(2_300, b, wrong))
        assertEquals(Verdict.OTHER, tracker.frame(2_700, b, null))
        assertNull(tracker.frame(4_700, b, null))
    }

    @Test
    fun aNewBoardRechecksEveryRunIncludingDepartedOnes() {
        val b = board()
        val t = VehicleTracker()
        assertEquals(Verdict.YOURS, t.frame(1_000, b))
        assertEquals(Verdict.YOURS, t.frame(1_500, b))
        val late = own.toBuilder().setTripId("c").setServesTo(false).setState(DueState.DUE_STATE_DEPARTED).build()
        val updated = board(listOf(own, other, late), at = 2_000)
        assertEquals(Verdict.DISPLAY, t.frame(2_100, updated, null))
    }

    @Test
    fun identifyOnlyUsesPublishedNamesAndOnlyOpensConfirmedMatchingTrips() {
        val fix = CameraFix(coord(46.9, 7.4), 5f)
        assertNull(identifyRequest(Display("10", "Unrelated private text"), board(), 300, fix))
        assertNull(identifyRequest(display, board(), 41_000, fix))
        val request = identifyRequest(display, board(), 300, fix)!!
        assertEquals(own.headsign, request.headsign)
        assertFalse(request.hasBearing())
        val candidate =
            IdentifyCandidate.newBuilder()
                .setTripId("x")
                .setServiceDate("2026-12-16")
                .setHeadsign(own.headsign)
                .setLine(own.line)
        val reply = IdentifyResponse.newBuilder().addCandidates(candidate)
        assertNull(reply.setResult(IdentifyResult.IDENTIFY_RESULT_AMBIGUOUS).build().tripFor(display))
        assertEquals("x", reply.setResult(IdentifyResult.IDENTIFY_RESULT_MATCH).build().tripFor(display)?.id)
        assertNull(reply.build().tripFor(Display("9", "Wabern")))
    }
}
