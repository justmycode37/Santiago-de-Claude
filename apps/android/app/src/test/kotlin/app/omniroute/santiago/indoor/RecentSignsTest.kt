package app.omniroute.santiago.indoor

import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationFixture
import app.omniroute.santiago.stations.StationScript
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Earlier sign readings ([RecentStationSigns]) and when a station view may use them ([IndoorSession.recentSigns]), and
 * departure boards that could be more than one train, on the made-up station of stations3d/_fixture.js (platforms 1–4;
 * the graph spans x −40..50, y −40..14).
 */
class RecentSignsTest {
    @get:org.junit.Rule val sharedRules = app.omniroute.santiago.kante.SharedRules.use()

    private val raw: Station3D.Model by lazy { Station3D.parseModel(StationScript.parse(StationFixture.SCRIPT)) }
    private val m: IndoorModel by lazy { IndoorModel.of(raw, "2026-12-16") }

    private val sessions = mutableListOf<IndoorSession>()

    private fun session(seed: Int) =
        IndoorSession(m, IndoorFilter.Options(particles = 300), seed = seed).also { sessions.add(it) }

    @After
    fun release() {
        sessions.forEach { it.close() }
    }

    private fun fixAt(s: IndoorSession, x: Double, y: Double, acc: Double?, nowMs: Long, takenMs: Long = nowMs) {
        val (lat, lng) = m.toLatLng(x, y)
        s.gps(lat, lng, acc, nowMs, takenMs)
    }

    // ------------------------------------------------------------------ the cache

    @Test
    fun cacheKeepsFiveAndExpiresOnItsClock() {
        var now = 1_000L
        val c = RecentStationSigns { now }
        c.remember("  ") // blank: nothing
        for (i in 1..7) {
            c.remember("Gleis $i")
            now += 1_000
        }
        val five = c.take()
        assertEquals((3..7).map { "Gleis $it" }, five.map { it.text }) // the newest five, oldest first
        assertEquals(3_000L, five.first().readMs)
        assertTrue(c.take().isEmpty()) // handed out once

        now = 10_000
        c.remember("Gleis 1")
        now += RecentStationSigns.TTL_MS // exactly 120 s: still there
        c.remember("Gleis 2")
        now += 1
        assertEquals(listOf("Gleis 2"), c.take().map { it.text }) // the first expired

        c.remember("Gleis 3")
        c.clear()
        assertTrue(c.take().isEmpty())
        // a clock that went back (never on a monotonic one): the reading is dropped, not kept forever
        c.remember("Gleis 4")
        now -= 5_000
        assertTrue(c.take().isEmpty())
        // over-long text is cut
        c.remember("x".repeat(2_000))
        assertEquals(RecentStationSigns.MAX_CHARS, c.take().single().text.length)
    }

    // ------------------------------------------------------------------ evidence

    private val reading = listOf(RecentSign("Gleis 1 Sektor C", 100_000))

    @Test
    fun noFixNoUse() {
        val s = session(1)
        assertTrue(s.recentSigns(reading, 110_000).isEmpty())
        assertNull(s.shown())
        assertFalse(s.live) // an earlier reading never places you on its own
    }

    @Test
    fun inaccurateOrUnknownAccuracyIsNotEvidence() {
        val s = session(2)
        fixAt(s, 0.0, -34.0, 60.0, 110_000)
        assertTrue(s.recentSigns(reading, 110_000).isEmpty())
        val u = session(3)
        fixAt(u, 0.0, -34.0, null, 110_000)
        assertTrue(u.recentSigns(reading, 110_000).isEmpty())
    }

    @Test
    fun remoteFixIsNotEvidence() {
        val s = session(4)
        fixAt(s, 2_000.0, 0.0, 10.0, 110_000) // another station
        assertTrue(s.away)
        assertTrue(s.recentSigns(reading, 110_000).isEmpty())
        val n = session(5)
        fixAt(n, 110.0, 0.0, 10.0, 110_000) // 60 m outside the station: near enough for GPS, not for old readings
        assertFalse(n.away)
        assertFalse(n.nearNow(110_000))
        assertTrue(n.recentSigns(reading, 110_000).isEmpty())
    }

    @Test
    fun staleFixIsNotEvidence() {
        val s = session(6)
        fixAt(s, 0.0, -34.0, 8.0, nowMs = 140_000, takenMs = 105_000) // 35 s old
        assertTrue(s.recentSigns(reading, 140_000).isEmpty())
        assertFalse(s.nearNow(140_000))
        // a fix "from the future" on the session's clock is not fresh evidence either
        assertFalse(s.nearNow(100_000))
    }

    @Test
    fun futureFixNeitherAdmitsSignsNorBlocksTheNextValidFix() {
        val s = session(11)
        fixAt(s, 0.0, -34.0, 8.0, nowMs = 110_000, takenMs = 125_000)
        assertTrue(s.recentSigns(reading, 110_000).isEmpty())
        assertNull(s.shown())
        fixAt(s, 0.0, -34.0, 8.0, nowMs = 111_000)
        assertEquals(1, s.recentSigns(reading, 111_000).size)
    }

    @Test
    fun readingFarInTimeFromTheFixOrBeforeYouWereAwayIsNotUsed() {
        val s = session(7)
        fixAt(s, 0.0, -34.0, 8.0, 200_000) // 100 s after the reading: too far apart
        assertTrue(s.recentSigns(reading, 200_000).isEmpty())

        val t = session(8)
        fixAt(t, 1_000.0, 0.0, 10.0, 105_000) // away after the reading …
        fixAt(t, 0.0, -34.0, 8.0, 115_000) // … then here
        assertTrue(t.recentSigns(reading, 115_000).isEmpty())
        // a reading made after that far fix is from here
        val r = t.recentSigns(listOf(RecentSign("Gleis 1 Sektor C", 110_000)), 115_000)
        assertEquals(1, r.size)
        assertFalse(r[0].repeated)
    }

    @Test
    fun usedOnceAndDedupedWithDirectReadings() {
        val s = session(9)
        fixAt(s, 0.0, -34.0, 8.0, 110_000)
        assertTrue(s.nearNow(110_000))
        val signs =
            listOf(
                RecentSign("Gleis 1 Sektor C", 100_000),
                RecentSign("GLEIS 1 SEKTOR C!", 105_000),
                RecentSign("Gleis 3", 120_000),
            ) // read after "now": ignored
        val r = s.recentSigns(signs, 110_000)
        assertEquals(listOf(false, true), r.map { it.repeated }) // the same text within 15 s is the same sign
        assertEquals(SignMatch.Kind.PLATFORM, r[0].match.observations.first().kind)
        assertTrue(s.recentSigns(signs, 111_000).isEmpty()) // each reading counts once
        // the same sign read here within 15 s of that reading is not new evidence; later it is
        assertTrue(s.sign("Gleis 1 Sektor C", 112_000)!!.repeated)
        assertFalse(s.sign("Gleis 1 Sektor C", 140_000)!!.repeated)
    }

    @Test
    fun expiredReadingIsNotUsed() {
        val s = session(10)
        fixAt(s, 0.0, -34.0, 8.0, 221_000)
        assertTrue(s.recentSigns(listOf(RecentSign("Gleis 1", 100_000)), 221_000).isEmpty()) // 121 s old
    }

    // ------------------------------------------------------------------ departure boards

    @Test
    fun boardMatchesOnePlatformOnly() {
        fun board(text: String, deps: List<SignMatch.Departure>) =
            SignMatch.match(text, m, deps).observations.filter { it.kind == SignMatch.Kind.BOARD }
        val one =
            board(
                "IC 8 Brig 10:02",
                listOf(SignMatch.Departure("3", "IC 8", "Brig"), SignMatch.Departure("3", "IC 8", "Brig")),
            )
        assertEquals(listOf("3"), one.single().refs) // the same train listed twice at one platform: fine
        // the same train at two platforms (a split, or a platform change): which one is it?
        assertTrue(
            board(
                    "IC 8 Brig",
                    listOf(SignMatch.Departure("3", "IC 8", "Brig"), SignMatch.Departure("4", "IC 8", "Brig")),
                )
                .isEmpty(),
        )
        // a board listing two trains that leave from different platforms
        assertTrue(
            board(
                    "IC 8 Brig 10:02 IR 15 Luzern 10:04",
                    listOf(SignMatch.Departure("3", "IC 8", "Brig"), SignMatch.Departure("1", "IR 15", "Luzern")),
                )
                .isEmpty(),
        )
        // one possible match at a platform the model does not have, or without a platform: no evidence
        assertTrue(
            board(
                    "IC 8 Brig",
                    listOf(SignMatch.Departure("3", "IC 8", "Brig"), SignMatch.Departure("9", "IC 8", "Brig")),
                )
                .isEmpty(),
        )
        assertTrue(
            board(
                    "IC 8 Brig",
                    listOf(SignMatch.Departure("3", "IC 8", "Brig"), SignMatch.Departure(null, "IC 8", "Brig")),
                )
                .isEmpty(),
        )
        // a departure that does not fit the text does not make it ambiguous
        assertEquals(
            listOf("3"),
            board(
                    "IC 8 Brig",
                    listOf(SignMatch.Departure("3", "IC 8", "Brig"), SignMatch.Departure("1", "IR 15", "Luzern")),
                )
                .single()
                .refs,
        )
    }

    @Test
    fun earlierReadingsReadBoardsWithTheStationsDepartures() {
        val s = session(11)
        fixAt(s, 0.0, -34.0, 8.0, 110_000)
        val deps = listOf(SignMatch.Departure("3", "IC 8", "Brig"))
        val r = s.recentSigns(listOf(RecentSign("IC 8 Brig 10:02", 100_000)), 110_000, deps).single()
        val o = r.match.observations.single()
        assertEquals(SignMatch.Kind.BOARD, o.kind)
        assertEquals(listOf("3"), o.refs)
        // ambiguous with the station's departures: nothing to count
        val t = session(12)
        fixAt(t, 0.0, -34.0, 8.0, 110_000)
        val amb = deps + SignMatch.Departure("4", "IC 8", "Brig")
        assertTrue(
            t.recentSigns(listOf(RecentSign("IC 8 Brig", 100_000)), 110_000, amb).single().match.observations.isEmpty(),
        )
        // and the same for a sign read here
        assertTrue(t.sign("IC 8 Brig", 130_000, amb)!!.match.observations.isEmpty())
    }
}
