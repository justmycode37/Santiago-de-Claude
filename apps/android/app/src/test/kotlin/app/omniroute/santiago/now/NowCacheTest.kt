package app.omniroute.santiago.now

import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import java.nio.file.Files
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Place
import kante.v1.PlanOptions
import kante.v1.PlanResponse
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.StopCall
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

class NowCacheTest {
    @get:Rule val rules = SharedRules.use()

    private val here = Place.newBuilder().setName("Your location").setPos(coord(47.3769123, 8.5417456)).build()
    private val home =
        Place.newBuilder().setId("st:8503000").setName("Zürich HB").setPos(coord(47.3779, 8.5402)).build()
    private val options = PlanOptions.getDefaultInstance()

    private fun planLeavingAt(dep: Int): PlanResponse {
        val ride =
            RideLeg.newBuilder()
                .setTripId("t1")
                .setServiceDate("2026-12-29")
                .setLine(Line.newBuilder().setName("S5"))
                .setFrom(
                    StopCall.newBuilder()
                        .setDep(dep)
                        .setQuay(Quay.newBuilder().setStationName("Zürich Stadelhofen").setLabel("1")),
                )
                .setTo(StopCall.newBuilder().setArr(dep + 600))
                .build()
        val journey =
            Journey.newBuilder()
                .setId("j1")
                .setDep(dep)
                .setArr(dep + 600)
                .addLegs(Leg.newBuilder().setRide(ride))
                .build()
        return PlanResponse.newBuilder().addJourneys(journey).build()
    }

    @Test
    fun restoresKeptAnswerImmediatelyAndRoundsOrigin() {
        val dir = Files.createTempDirectory("now-cache").toFile()
        try {
            val now = 1_798_500_000
            val query = NowQuery(here, home, options, lessOutside = false)
            val answer = NowAnswer(query, planLeavingAt(now + 600), live = true, page = 0)

            val writer = NowCache(dir)
            writer.write("target:home", query, answer, now, keep = true)
            writer.flushForTests()

            val reader = NowCache(dir)
            val restored = reader.read("target:home", home, here, options, lessOutside = false, null, now + 60, true)
            assertNotNull(restored)
            assertTrue(restored!!.stale)
            assertEquals(now, restored.at)
            assertEquals(1, restored.answer.plan.journeysCount)

            // Also works before a fresh GPS fix arrives (from = null), using the ~10 m rounded origin.
            val beforeGps = reader.read("target:home", home, null, options, lessOutside = false, null, now + 60, true)
            assertNotNull(beforeGps)
            assertEquals(NowCache.round10m(47.3769123), beforeGps!!.answer.query.from.pos.lat, 1e-6)
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun keepsNothingWhenSearchHistoryIsOffAndExpiresAfterTwelveHours() {
        val dir = Files.createTempDirectory("now-cache-off").toFile()
        try {
            val now = 1_798_500_000
            val query = NowQuery(here, home, options, lessOutside = false)
            val answer = NowAnswer(query, planLeavingAt(now + 600), live = true, page = 0)

            val cache = NowCache(dir)
            cache.write("target:home", query, answer, now, keep = false)
            cache.flushForTests()
            assertNull(cache.read("target:home", home, here, options, lessOutside = false, null, now + 60, true))

            cache.write("target:home", query, answer, now, keep = true)
            cache.flushForTests()
            // Reading with keep = false returns nothing.
            assertNull(cache.read("target:home", home, here, options, lessOutside = false, null, now + 60, false))
            // Expired after 12 h.
            assertNull(
                cache.read(
                    "target:home",
                    home,
                    here,
                    options,
                    lessOutside = false,
                    null,
                    now + NowCache.MAX_AGE_S,
                    true,
                ),
            )
            // Moved > 200 m away ignores stale card.
            val far = Place.newBuilder().setName("Far").setPos(coord(47.381, 8.5417)).build()
            assertNull(cache.read("target:home", home, far, options, lessOutside = false, null, now + 60, true))
            // Different options ignores stale card.
            assertNull(cache.read("target:home", home, here, options, lessOutside = true, null, now + 60, true))
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun largeAnswersPushTheOldestOutInMemoryAndOnDisk() {
        val dir = Files.createTempDirectory("now-cache-large").toFile()
        try {
            val now = 1_798_500_000
            val query = NowQuery(here, home, options, lessOutside = false)
            val plan = planLeavingAt(now + 600)
            val large = plan.toBuilder().setJourneys(0, plan.getJourneys(0).toBuilder().setId("j".repeat(500_000)))
            val answer = NowAnswer(query, large.build(), live = true, page = 0)
            val cache = NowCache(dir)
            repeat(8) { cache.write("target:$it", query, answer, now + it, keep = true) }
            val (count, bytes) = cache.sizeForTests()
            assertEquals(4, count)
            assertTrue(bytes <= NowCache.MAX_BYTES)
            fun NowCache.has(n: Int) =
                read("target:$n", home, here, options, lessOutside = false, null, now + 60, true) != null
            assertTrue(!cache.has(3) && cache.has(4) && cache.has(7))
            // What was written together is there after a restart.
            cache.flushForTests()
            val again = NowCache(dir)
            assertTrue(!again.has(3) && again.has(4) && again.has(7))
            // One that is too large by itself is not kept, and the others stay.
            val huge = large.setJourneys(0, plan.getJourneys(0).toBuilder().setId("j".repeat(NowCache.MAX_BYTES)))
            cache.write("target:huge", query, NowAnswer(query, huge.build(), true, page = 0), now, keep = true)
            assertEquals(4, cache.sizeForTests().first)
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun whatIsOverGoesFromTheDiskAndClearingWins() {
        val dir = Files.createTempDirectory("now-cache-old").toFile()
        try {
            val now = 1_798_500_000
            val query = NowQuery(here, home, options, lessOutside = false)
            val answer = NowAnswer(query, planLeavingAt(now + 600), live = true, page = 0)
            NowCache(dir).apply {
                write("target:home", query, answer, now, keep = true)
                flushForTests()
            }
            assertEquals(1, dir.list().orEmpty().size)
            NowCache(dir).apply {
                dropExpired(now + NowCache.MAX_AGE_S)
                // (it is read, and then written)
                repeat(2) { flushForTests() }
                assertEquals(0, sizeForTests().first)
            }
            assertTrue(dir.list().orEmpty().isEmpty())
            NowCache(dir).apply {
                write("target:home", query, answer, now, keep = true)
                clear()
                flushForTests()
            }
            assertTrue(dir.list().orEmpty().isEmpty())
        } finally {
            dir.deleteRecursively()
        }
    }
}
