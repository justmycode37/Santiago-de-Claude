package app.omniroute.santiago.indoor

import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.StartupPolicy
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationFixture
import app.omniroute.santiago.stations.StationScript
import kotlin.math.PI
import kotlin.math.hypot
import kotlin.math.sin
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The indoor filter, sign matcher and session on the made-up station of stations3d/_fixture.js (levels −1 underpass, 0
 * platforms, 1 overpass; platform 1 has sectors A, B, C at x = −40, 0, 40). Real Rust sessions with fixed seeds
 * exercise the same positioning and matching logic as the device.
 */
class IndoorTest {
    @get:org.junit.Rule val sharedRules = app.omniroute.santiago.kante.SharedRules.use()

    private val raw: Station3D.Model by lazy { StationScript.model(StationFixture.SCRIPT) }
    private val m: IndoorModel by lazy { IndoorModel.of(raw, "2026-12-16") }

    private val sessions = mutableListOf<java.io.Closeable>()

    private fun filter(n: Int, seed: Int) = IndoorFilter(m, IndoorFilter.Options(n), seed).also { sessions.add(it) }

    private fun session(n: Int, seed: Int) = IndoorSession(m, IndoorFilter.Options(n), seed).also { sessions.add(it) }

    @After
    fun release() {
        sessions.forEach { it.close() }
    }

    private fun li(level: Double) = m.levelIndex(level)!!

    // ------------------------------------------------------------------ model

    @Test
    fun modelGraph() {
        assertEquals(listOf(-1.0, 0.0, 1.0), m.levels.map { it.id })
        assertEquals(21, m.n)
        assertEquals(24, m.ne)
        assertEquals(-5.0, m.z[4], 1e-9) // node 4 on the underpass, z from the model's levels
        // stairs 4 → 7: 10 m across, 5 m up: walking length along the slope
        val e = (0 until m.ne).first { m.ea[it] == 4 && m.eb[it] == 7 }
        assertEquals(hypot(10.0, 5.0), m.elen[e], 1e-9)
        assertEquals(90.0, m.ebear[e], 1e-9)
        // the escalator 14 → 17 is one-way: it cannot be left from 17
        val esc = (0 until m.ne).first { m.ek[it] == IndoorModel.ESCALATOR }
        assertEquals(14, m.ea[esc])
        assertEquals(17, m.eb[esc])
        assertTrue(m.ef[esc] and IndoorModel.F_ONEWAY != 0)
        // landmarks: platforms, sector centres (no sector-sign props), the entrance, named areas, the ticket office
        assertEquals(5, m.landmarks.count { it.kind == IndoorModel.LandmarkKind.PLATFORM })
        assertEquals(
            listOf("1:A", "1:B", "1:C"),
            m.landmarks.filter { it.kind == IndoorModel.LandmarkKind.SECTOR }.map { it.text },
        )
        assertTrue(
            m.landmarks.any { it.kind == IndoorModel.LandmarkKind.SHOP && it.text == "Kiosk" && it.li == li(-1.0) },
        )
        assertTrue(m.landmarks.any { it.kind == IndoorModel.LandmarkKind.EXIT && it.text == "Station square" })
    }

    @Test
    fun nearEdgesAndOutside() {
        val hit = filter(300, seed = 23).prior(li(-1.0), 0.0, -14.0, 2.0) as IndoorFilter.Tracking
        assertEquals(-1.0, hit.level, 0.0)
        assertEquals(0.0, hit.x, 1.0)
        assertEquals(-14.0, hit.y, 1.0)
        assertEquals(0.0, m.outside(0.0, 0.0), 1e-9)
        assertEquals(100.0, m.outside(150.0, 0.0), 1e-6) // graph spans x −40..50
    }

    @Test
    fun angles() {
        assertEquals(-20.0, angDiff(350.0, 10.0), 1e-9)
        assertEquals(20.0, angDiff(10.0, 350.0), 1e-9)
        assertEquals(-180.0, angDiff(0.0, 180.0), 1e-9)
        assertEquals(10.0, angDiff(-710.0, 0.0), 1e-9)
    }

    // ------------------------------------------------------------------ signs

    @Test
    fun parseSigns() {
        SignMatch.parse("Gleis 7 Sektor A").let {
            assertEquals(listOf("7"), it.platforms)
            assertEquals(listOf("A"), it.sectors)
            assertTrue(it.platformWord)
        }
        SignMatch.parse("Gleise 3–18 →").let {
            assertEquals(listOf(3 to 18), it.ranges)
            assertTrue(it.arrows)
            assertTrue(it.platforms.isEmpty())
        }
        SignMatch.parse("Gleise 3 - 18").let {
            assertEquals(listOf(3 to 18), it.ranges)
            assertTrue(it.platforms.isEmpty())
        }
        assertEquals(listOf("31", "32"), SignMatch.parse("Voies 31/32").platforms)
        assertEquals(listOf("4"), SignMatch.parse("Binario 4").platforms)
        SignMatch.parse("7 A").let {
            assertEquals(listOf("7"), it.platforms)
            assertEquals(listOf("A"), it.sectors)
            assertTrue(it.bare)
        }
        assertEquals(listOf("A", "B", "C"), SignMatch.parse("Secteurs A-C").sectors)
        assertEquals(listOf("B"), SignMatch.parse("Kante B").platforms)
        assertTrue(SignMatch.parse("Sortie / Uscita").exit)
        assertEquals("zurich hb gleis 3", SignMatch.norm("Zürich HB — Gleis 3!"))
        assertEquals("gleis l", SignMatch.norm("Gleis |"))
    }

    @Test
    fun fuzzyNames() {
        assertEquals(1.0, SignMatch.contains("ausgang station square", "Station square"), 1e-9)
        assertTrue(SignMatch.contains("statlon square", "Station square") >= 0.82) // one misread letter
        assertEquals(0.0, SignMatch.contains("bahnhofplatz", "Station square"), 1e-9)
        assertEquals(1.0, SignMatch.contains("bahnhofplatz", "Bahnhofplatz (main hall)"), 1e-9)
        assertEquals(0.0, SignMatch.contains("kio", "Kiosk"), 1e-9) // short names need the whole word
    }

    @Test
    fun platformSignWithSector() {
        val r = SignMatch.match("Gleis 1 Sektor B", m)
        val o = r.observations.first()
        assertEquals(SignMatch.Kind.PLATFORM, o.kind)
        assertEquals(0.9, o.strength, 1e-9)
        assertEquals(1, o.candidates.size)
        assertEquals(0.0, o.candidates[0].x, 1e-9)
        assertEquals(17.0, o.candidates[0].y, 1e-9)
        assertEquals(li(0.0), o.candidates[0].li)
        assertEquals(15.0, o.candidates[0].sigma, 1e-9)
    }

    @Test
    fun signsNeverInventEvidence() {
        // a platform the station does not have says nothing
        assertTrue(SignMatch.match("Gleis 9 Sektor A", m).observations.isEmpty())
        // a sector letter the model does not have: the platform only, at its stop, as strong as a bare number
        val r = SignMatch.match("Gleis 1 Sektor F", m).observations.first()
        assertEquals(0.75, r.strength, 1e-9)
        assertTrue(r.sectors.isEmpty())
        assertEquals(40.0, r.candidates[0].sigma, 1e-9)
        // nothing at all
        assertTrue(SignMatch.match("Rauchen verboten", m).observations.isEmpty())
    }

    @Test
    fun directionAndPlaces() {
        val dir = SignMatch.match("Gleise 1-4 →", m).observations.first()
        assertEquals(SignMatch.Kind.DIRECTION, dir.kind)
        assertEquals(0.35, dir.strength, 1e-9)
        assertTrue(dir.candidates.isNotEmpty())
        assertTrue(dir.candidates.all { it.li != li(0.0) }) // the far ends of the ways up to the platforms
        val kiosk = SignMatch.match("KIOSK", m).observations.first()
        assertEquals(SignMatch.Kind.SHOP, kiosk.kind)
        assertEquals(0.5, kiosk.strength, 1e-9)
        val board = SignMatch.match("IC 8 Brig 10:02", m, listOf(SignMatch.Departure("3", "IC 8", "Brig")))
        assertEquals(SignMatch.Kind.BOARD, board.observations.first().kind)
    }

    @Test
    fun describeInYourLanguage() {
        val de = mapOf("On platform" to "Auf Gleis", "sector" to "Sektor")
        val r = SignMatch.match("Voie 1 secteur B", m)
        assertEquals("Auf Gleis 1, Sektor B", SignMatch.describe(r.observations.first()) { de[it] ?: it })
        assertEquals("Nothing on this sign matches this station.", SignMatch.explain(SignMatch.match("xyz", m)) { it })
    }

    // ------------------------------------------------------------------ filter

    @Test
    fun missingModuleNeverPlacesYou() {
        assertTrue(m.levels.isNotEmpty()) // The survey was loaded while the module was still available.
        val original = Rules.forTests
        try {
            Rules.forTests = { null }
            val s = session(300, seed = 0)
            assertFalse(s.filter.available)
            s.here(0.0, 10.0, -14.0, 100L)
            assertFalse(s.live)
            assertFalse(s.filter.initialised)
            assertFalse(s.journeyStart("1", 200L))
            assertNull(s.shown())
        } finally {
            Rules.forTests = original
        }
    }

    @Test
    fun closingAStationReleasesItsHandleOnceEvenWithLateSensorCallbacks() {
        val original = checkNotNull(Rules.forTests)
        val events = mutableListOf<String>()
        try {
            Rules.forTests = { query ->
                JSONObject(query).optJSONObject("indoor")?.let { events.add(it.keys().next()) }
                original(query)
            }
            val s = session(300, seed = 12)
            s.here(0.0, 10.0, -14.0, 100L)
            assertNotNull(s.shown())
            s.close()
            s.close()
            s.step(200L, 0.7, 90.0, 20.0)
            assertFalse(s.filter.available)
            assertFalse(s.filter.initialised)
            assertNull(s.shown())
            assertEquals(IndoorFilter.Unknown, s.filter.estimate())
            assertEquals(listOf("open", "event", "event", "close"), events)
        } finally {
            Rules.forTests = original
        }
    }

    @Test
    fun closedViewKeepsOnlyItsStationUntilTheDeadline() {
        val retained = IndoorRetention()
        val at = 10_000L
        val date = "2026-12-08"
        val until = at + StartupPolicy.indoorRetentionMs
        val timers = mutableListOf<() -> Unit>()
        var cancelled = 0
        fun leave(seed: Int): IndoorSession {
            val session = session(300, seed)
            session.here(0.0, 10.0, -14.0, at)
            retained.park(session, date, at) { expire ->
                timers.add(expire)
                val cancel: () -> Unit = { cancelled++ }
                cancel
            }
            return session
        }
        val first = leave(10)
        assertTrue(first === retained.take(m.key, date, until - 1))
        val second = leave(11)
        timers.first()()
        assertTrue(second.filter.available)
        assertNull(retained.take(m.key, date, until))
        assertFalse(second.filter.available)
        val other = leave(12)
        assertNull(retained.take("other", date, at))
        assertFalse(other.filter.available)
        leave(13)
        assertNull(retained.take(m.key, "2026-12-09", at))
        leave(14)
        assertNull(retained.take(m.key, date, at - 1))
        val timed = leave(15)
        timers.last()()
        assertFalse(timed.filter.available)
        val background = leave(16)
        retained.discard()
        assertFalse(background.filter.available)
        assertNull(retained.take(m.key, date, at))
        assertEquals(timers.size, cancelled)
    }

    @Test
    fun missingRetentionDecisionDiscardsThePosition() {
        val held = IndoorRetention()
        val s = session(300, 21)
        s.here(0.0, 10.0, -14.0, 100L)
        held.park(s, "today", 100L) { {} }
        val original = checkNotNull(Rules.forTests)
        try {
            Rules.forTests = { query ->
                if (JSONObject(query).optJSONObject("indoor")?.has("retain") == true) null else original(query)
            }
            assertNull(held.take(m.key, "today", 110L))
            assertFalse(s.filter.available)
        } finally {
            Rules.forTests = original
        }
    }

    @Test
    fun stepsAloneNeverPlaceYou() {
        val f = filter(300, seed = 1)
        repeat(10) { f.step(it * 0.6, 0.7, 90.0, 20.0) }
        assertEquals(IndoorFilter.Unknown, f.estimate())
        assertFalse(f.initialised)
    }

    @Test
    fun gpsFarFromEveryPathPlacesNobody() {
        val f = filter(300, seed = 2)
        val (lat, lng) = m.toLatLng(500.0, 500.0)
        f.gps(0.0, lat, lng, 10.0)
        assertFalse(f.initialised)
    }

    @Test
    fun sectorSignPlacesYouOnThePlatform() {
        val f = filter(600, seed = 3)
        SignMatch.apply(f, SignMatch.match("Gleis 1 Sektor A", m), 0.0)
        val e = f.estimate() as IndoorFilter.Tracking
        assertEquals(0.0, e.level, 0.0)
        assertTrue("near sector A: ${e.x}, ${e.y}", hypot(e.x + 40, e.y - 17) < 20)
    }

    @Test
    fun walkingUpTheStairsChangesTheFloor() {
        // From node 4, roughly 31 stair treads cover the 11.18 m incline to 7, then full strides towards 16.
        for (baro in listOf(true, false)) {
            val f = filter(800, seed = 4)
            f.prior(li(-1.0), 0.0, -14.0, 3.0)
            var t = 0.0
            if (baro) f.pressure(t, zMetres = 100.0)
            var z = 100.0
            repeat(36) { i ->
                t += 0.6
                f.step(t, 0.7, 90.0, 20.0)
                if (i == 9) {
                    val climbing = f.estimate() as IndoorFilter.Tracking
                    assertEquals(-1.0, climbing.level, 0.0)
                    assertTrue("still climbing at step 10", climbing.x < 5)
                }
                if (baro) {
                    z = 100.0 + minOf(5.0, (i + 1) * 0.36 / hypot(10.0, 5.0) * 5.0)
                    f.pressure(t, zMetres = z)
                }
            }
            val e = f.estimate() as IndoorFilter.Tracking
            assertEquals("baro=$baro", 0.0, e.level, 0.0)
            assertTrue("baro=$baro prob ${e.levelProb}", e.levelProb > 0.8)
            assertTrue("baro=$baro at ${e.x}, ${e.y}", e.x > 12 && e.x < 31 && kotlin.math.abs(e.y + 14) < 3)
        }
    }

    @Test
    fun pressureSurgeIsHeldNotAFloorChange() {
        val f = filter(400, seed = 5)
        f.prior(li(0.0), 30.0, -14.0, 3.0)
        f.pressure(0.0, zMetres = 50.0)
        for (i in 1..4) f.pressure(i * 0.5, zMetres = 50.0 + i * 4.0) // 8 m/s: a train pushing air, not you
        assertEquals("disturbed", (f.estimate() as IndoorFilter.Tracking).evidence.baro)
        f.tick(3.0)
        val e = f.estimate() as IndoorFilter.Tracking
        assertEquals(0.0, e.level, 0.0)
        assertTrue(e.levelProb > 0.9)
    }

    @Test
    fun hesitantEstimateIsNotConfident() {
        // a fix that could be any floor around the stairs: never a sure floor from that alone
        val f = filter(600, seed = 6)
        val (lat, lng) = m.toLatLng(5.0, -14.0)
        f.gps(0.0, lat, lng, 40.0)
        val e = f.estimate() as IndoorFilter.Tracking
        assertFalse(e.confident)
        assertTrue(e.levelProbs.size >= 2)
    }

    @Test
    fun repeatableWithSeed() {
        fun run(): IndoorFilter.Tracking {
            val f = filter(300, seed = 42)
            f.prior(li(-1.0), 0.0, -14.0, 3.0)
            repeat(8) { f.step(it * 0.6, 0.7, 0.0, 25.0) }
            return f.estimate() as IndoorFilter.Tracking
        }
        val a = run()
        val b = run()
        assertEquals(a.x, b.x, 0.0)
        assertEquals(a.y, b.y, 0.0)
    }

    // ------------------------------------------------------------------ session

    @Test
    fun sessionShowsNothingUntilYouAreThere() {
        val s = session(400, seed = 7)
        assertTrue(s.journeyStart("1", 0))
        assertFalse(s.journeyStart("1", 10)) // the same start counts once
        assertTrue(s.filter.initialised)
        assertNull(s.shown()) // the journey alone: no position
        // an old fix near the station does not say you are here now
        val (lat, lng) = m.toLatLng(0.0, -34.0)
        s.gps(lat, lng, 10.0, nowMs = 200_000, takenMs = 100_000)
        assertNull(s.shown())
        // a sign does
        val r = s.sign("Gleis 1 Sektor C", 201_000)!!
        assertFalse(r.repeated)
        assertNotNull(s.shown())
        assertTrue(s.sign("GLEIS 1 SEKTOR C", 205_000)!!.repeated) // the same sign within 15 s
        assertFalse(s.sign("Gleis 1 Sektor C", 230_000)!!.repeated)
    }

    @Test
    fun sessionAwayFromTheStation() {
        val s = session(300, seed = 8)
        val (lat, lng) = m.toLatLng(0.0, -34.0)
        s.gps(lat, lng, 8.0, nowMs = 1000)
        assertNotNull(s.shown())
        val far = m.toLatLng(2000.0, 0.0)
        s.gps(far.first, far.second, 20.0, nowMs = 2000)
        assertTrue(s.away)
        assertNull(s.shown())
        // an older fix than the last is dropped
        s.gps(lat, lng, 8.0, nowMs = 3000, takenMs = 1500)
        assertTrue(s.away)
    }

    @Test
    fun shownFloorOnlyWhenSure() {
        val s = session(600, seed = 9)
        s.here(0.0, -35.0, -14.0, 0) // the flat way along y = −14: no stairs within reach
        val sh = s.shown()!!
        assertTrue(sh.levelSure)
        assertEquals(0.0, sh.level!!, 0.0)
        val u = session(600, seed = 10)
        val (lat, lng) = m.toLatLng(5.0, -14.0)
        u.gps(lat, lng, 40.0, nowMs = 0)
        val us = u.shown()!!
        assertNull(us.level)
        assertFalse(us.levelSure)
        assertTrue(us.accuracy >= 3.0)
        assertEquals(us.levelProbs.sortedByDescending { it.second }, us.levelProbs)
    }

    // ------------------------------------------------------------------ sensors (pure parts)

    @Test
    fun stepDetectorCountsSteps() {
        val d = StepDetector()
        val steps = ArrayList<StepDetector.Step>()
        // 2 steps a second, ±2.5 m/s² vertical, phone flat (gravity on z), 50 Hz for 6 s
        var t = 0.0
        while (t < 6.0) {
            d.sample(0.0, 0.0, 9.81 + 2.5 * sin(2 * PI * 2 * t), t)?.let { steps.add(it) }
            t += 0.02
        }
        assertTrue("steps: ${steps.size}", steps.size in 9..12)
        assertTrue(steps.all { it.length in 0.45..0.95 })
        // standing still: none
        val still = StepDetector()
        var n = 0
        t = 0.0
        while (t < 5.0) {
            if (still.sample(0.0, 0.0, 9.81 + 0.05 * sin(13 * t), t) != null) n++
            t += 0.02
        }
        assertEquals(0, n)
    }

    @Test
    fun headingFusion() {
        val h = HeadingFusion()
        assertNull(h.heading)
        h.gyro(10.0)
        assertNull(h.heading) // nothing to turn yet
        h.compass(90.0, 0.0)
        assertEquals(90.0, h.heading!!, 1e-9)
        h.gyro(15.0)
        assertEquals(105.0, h.heading!!, 1e-9)
        // the compass pulls slowly: one second towards 90° moves 1/20 of the way
        h.compass(90.0, 1.0)
        assertEquals(105.0 - 15.0 / 20, h.heading!!, 1e-9)
        h.gyro(-110.0)
        assertTrue(h.heading!! > 354 && h.heading!! < 355)
    }

    @Test
    fun pressureSmoother() {
        val p = PressureSmoother()
        assertNull(p.sample(200.0, 0.0)) // not a pressure
        assertEquals(960.0, p.sample(960.0, 0.0)!!, 0.0)
        assertNull(p.sample(990.0, 0.5)) // under a second since the last
        p.sample(960.1, 0.7)
        assertEquals(960.2, p.sample(960.2, 1.2)!!, 1e-9) // median of 960, 990, 960.1, 960.2 (upper middle)
    }
}
