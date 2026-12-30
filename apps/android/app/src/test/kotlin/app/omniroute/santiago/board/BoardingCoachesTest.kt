package app.omniroute.santiago.board

import kante.v1.Quay
import kante.v1.StopCall
import kante.v1.Trip
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class BoardingCoachesTest {
    @get:org.junit.Rule val formationRules = app.omniroute.santiago.kante.SharedRules.use()

    @Test
    fun callSeqForHintMatchesQuayStationOrUic() {
        fun call(seq: Int, quayId: String, stationId: String, sloid: String, skipped: Boolean = false) =
            StopCall.newBuilder()
                .setSeq(seq)
                .setSkipped(skipped)
                .setQuay(Quay.newBuilder().setId(quayId).setStationId(stationId).setSloid(sloid))
                .build()
        val trip =
            Trip.newBuilder()
                .addCalls(call(1, "q1", "8507000", "ch:1:sloid:7000:0:7"))
                .addCalls(call(2, "q2", "8503000", "ch:1:sloid:3000:1:12", skipped = true))
                .addCalls(call(3, "q3", "8509000", "ch:1:sloid:9000:0:1"))
                .build()
        assertEquals(1, callSeqForHint(trip, "q1"))
        assertEquals(3, callSeqForHint(trip, "ch:1:sloid:9000:0:1"))
        assertEquals(3, callSeqForHint(trip, "8509000"))
        assertEquals(1, callSeqForHint(trip, "ch:1:sloid:7000"))
        assertNull(callSeqForHint(trip, "q2")) // skipped
        assertNull(callSeqForHint(trip, ""))
        assertNull(callSeqForHint(trip, null))
    }

    @Test
    fun resolvePlatformHintReadsQuayIdsAndLabels() {
        val quays =
            listOf(
                Quay.newBuilder().setId("q7").setSloid("ch:1:sloid:3000:0:7").setLabel("7").build(),
                Quay.newBuilder().setId("q12").setSloid("ch:1:sloid:3000:1:12").setLabel("12 A-C").build(),
            )
        assertEquals("12", resolvePlatformHint("q12", quays))
        assertEquals("7", resolvePlatformHint("ch:1:sloid:3000:0:7", quays))
        assertEquals("7", resolvePlatformHint("7", quays))
        assertEquals("12", resolvePlatformHint("Gleis 12", quays))
        assertNull(resolvePlatformHint("99", quays))
        assertNull(resolvePlatformHint(" ", quays))
        assertEquals("4", resolvePlatformHint("4", emptyList()))
    }
}
