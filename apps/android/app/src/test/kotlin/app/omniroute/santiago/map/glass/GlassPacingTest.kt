package app.omniroute.santiago.map.glass

import kotlin.math.roundToLong
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

private const val MS = 1_000_000L
private const val VSYNC = 1000.0 / 60

class GlassPacingTest {
    // --- GlassFrameMeter: which motion is persistently slow ----------------------------------------------------------

    @Test
    fun swiftShaderGlassPanTripsOnTheThirdSlowFrame() {
        // The measured case: glass on at ~18 fps (55 ms frames) while a finger pans at 60 Hz.
        val tripped = trips(reads = every(55.0, 0.0, 2000.0), moves = every(VSYNC, 3.0, 2000.0))
        assertEquals(3, tripped.first()) // frame 0 starts the run, frames 1..3 are slow: 165 ms into the pan
        assertEquals(3, tripped[1] - tripped[0]) // a verdict starts a new run, so at most one per three frames
    }

    @Test
    fun measuredSpreadWithSomeFastFramesStillTrips() {
        // Vsync-quantized frames around the measured mean and p95 (55 / 63 ms), one in seven a 30 fps frame.
        val pattern = listOf(50.0, 66.7, 50.0, 33.3, 50.0, 66.7, 50.0)
        val tripped = trips(reads = cumulative(pattern, 30), moves = every(VSYNC, 2.0, 30 * 60.0))
        assertTrue(tripped.isNotEmpty())
        assertTrue("first verdict at frame ${tripped.first()}", tripped.first() <= 4)
    }

    @Test
    fun theSameDeviceWithoutGlassNeverTrips() {
        // Glass off measured 27.8 fps (36 ms), the old app 27.4 fps: that is the map's own pace, not slow glass.
        assertTrue(trips(every(36.0, 0.0, 10_000.0), every(VSYNC, 1.0, 10_000.0)).isEmpty())
        assertTrue(trips(every(36.5, 0.0, 10_000.0), every(VSYNC, 1.0, 10_000.0)).isEmpty())
    }

    @Test
    fun healthyAndFastInputPansNeverTrip() {
        assertTrue(trips(every(VSYNC, 0.0, 10_000.0), every(VSYNC, 5.0, 10_000.0)).isEmpty())
        assertTrue(trips(every(1000.0 / 120, 0.0, 10_000.0), every(1000.0 / 120, 2.0, 10_000.0)).isEmpty())
        // 30 fps under glass still keeps it: two vsyncs at 60 Hz are not slow.
        assertTrue(trips(every(2 * VSYNC, 0.0, 10_000.0), every(VSYNC, 5.0, 10_000.0)).isEmpty())
    }

    @Test
    fun theThresholdIsFortyEightMilliseconds() {
        assertTrue(trips(every(47.0, 0.0, 3000.0), every(VSYNC, 1.0, 3000.0)).isEmpty())
        assertEquals(3, trips(every(48.0, 0.0, 3000.0), every(VSYNC, 1.0, 3000.0)).first())
    }

    @Test
    fun isolatedSpikesNeverTrip() {
        // A 150 ms hitch every 10th frame and two in a row every 50th, on an otherwise 60 fps pan.
        val intervals =
            (1..600).map { i ->
                when {
                    i % 50 == 0 || i % 50 == 1 -> 150.0
                    i % 10 == 0 -> 150.0
                    else -> VSYNC
                }
            }
        val reads = listOf(0.0) + intervals.runningReduce(Double::plus)
        assertTrue(trips(reads, every(VSYNC, 3.0, reads.last())).isEmpty())
    }

    @Test
    fun theFirstFrameAfterARestAndAWarmUpFrameDoNotTrip() {
        val meter = GlassFrameMeter()
        // The last frame of the previous motion, ten seconds ago.
        assertFalse(meter.frame(ns(0.0), NO_DEMAND))
        // A new pan: its first frame waited for the finger, the second one built the shaders (400 ms).
        val reads = listOf(10_000.0, 10_400.0) + every(VSYNC, 10_400.0 + VSYNC, 12_000.0)
        assertTrue(trips(reads, every(VSYNC, 9_995.0, 12_000.0), meter, previousRead = 0.0).isEmpty())
    }

    @Test
    fun aStillMapWithMovingVehiclesNeverTrips() {
        // 30 Hz vehicle frames, and slow frames on a slow GPU, without a single camera change.
        assertTrue(trips(every(33.3, 0.0, 10_000.0), moves = emptyList()).isEmpty())
        assertTrue(trips(every(60.0, 0.0, 10_000.0), moves = emptyList()).isEmpty())
    }

    @Test
    fun aPausingFingerNeverTrips() {
        // A slow GPU, a finger that moves for two frames and holds still for 300 ms, again and again.
        val reads = ArrayList<Double>()
        val moves = ArrayList<Double>()
        for (k in 0 until 20) {
            val start = k * 420.0
            moves += every(VSYNC, start, start + 115.0)
            reads += listOf(start + 5, start + 60, start + 115)
        }
        assertTrue(trips(reads, moves).isEmpty())
        // The same with vehicle frames ticking at 30 Hz through every pause.
        val withVehicles = reads.toMutableList()
        for (k in 0 until 20) withVehicles += every(33.3, k * 420.0 + 150, k * 420.0 + 400)
        assertTrue(trips(withVehicles.sorted(), moves).isEmpty())
    }

    @Test
    fun aJankyMainThreadDragIsNotSlowGlass() {
        // The camera changes every 50 ms (main thread busy) and the renderer draws each change in 6 ms: the long
        // intervals are the input's pace, the renderer waited 44 ms for every change.
        val moves = every(50.0, 0.0, 5000.0)
        assertTrue(trips(reads = moves.map { it + 6.0 }, moves = moves).isEmpty())
    }

    @Test
    fun framesWithoutCameraChangesBreakTheRun() {
        // Slow frames where every third one is a tile or vehicle frame on a camera that just stopped.
        val reads = every(55.0, 0.0, 6000.0)
        val moves = reads.filterIndexed { i, _ -> i % 3 != 2 }.map { it + 54.0 }
        assertTrue(trips(reads, moves).isEmpty())
    }

    @Test
    fun clearForgetsTheRun() {
        val meter = GlassFrameMeter()
        var t = 0.0
        assertFalse(meter.frame(ns(t), NO_DEMAND))
        repeat(2) {
            t += 55
            assertFalse(meter.frame(ns(t), ns(t - 50)))
        }
        meter.clear() // a frame without glass
        repeat(3) {
            t += 55
            assertFalse(meter.frame(ns(t), ns(t - 50))) // the first one only starts a new run
        }
        t += 55
        assertTrue(meter.frame(ns(t), ns(t - 50)))
    }

    @Test
    fun aSparseSlowDragOnAFastGpuNeverTrips() {
        // The finger moves the camera every 60 ms and each change is drawn in 5 ms: the intervals are the input's.
        // (Dated by onCameraMove, which follows each frame, every frame would look like it waited 2 ms and trip.)
        val moves = every(60.0, 0.0, 6000.0)
        assertTrue(trips(reads = moves.map { it + 3.0 }, moves = moves).isEmpty())
        // The same drag with the occasional vehicle frame in between.
        val withVehicles = (moves.map { it + 3.0 } + every(100.0, 30.0, 6000.0)).sorted()
        assertTrue(trips(withVehicles, moves).isEmpty())
    }

    @Test
    fun verySlowFramesUnderAMovingFingerTrip() {
        // 120 ms a frame: the input of the next frame comes long before the frame ends, so every frame counts.
        assertEquals(3, trips(every(120.0, 0.0, 3000.0), every(VSYNC, 1.0, 3000.0)).first())
        // So does a frame slower than any callback window, as long as it is no stall.
        assertEquals(3, trips(every(400.0, 0.0, 4000.0), every(VSYNC, 1.0, 4000.0)).first())
    }

    @Test
    fun staleInputAndStallsNeverCount() {
        val meter = GlassFrameMeter()
        // A frame, input right after it, then nothing drew it for five seconds (the app was away, a style loaded).
        assertFalse(meter.frame(ns(0.0), NO_DEMAND))
        assertFalse(meter.frame(ns(5000.0), ns(2.0)))
        // Stalls of 600 ms under a moving finger are not a pace.
        assertTrue(trips(every(600.0, 0.0, 10_000.0), every(VSYNC, 1.0, 10_000.0)).isEmpty())
        // An animation that starts after a rest: its first frame says nothing.
        val animation = GlassFrameMeter()
        assertFalse(animation.frame(ns(0.0), NO_DEMAND))
        assertFalse(animation.frame(ns(3000.0), CONTINUOUS_DEMAND))
        assertFalse(animation.frame(ns(3016.0), CONTINUOUS_DEMAND))
        assertFalse(animation.frame(ns(3032.0), CONTINUOUS_DEMAND))
    }

    @Test
    fun flingFramesArePacedByTheRenderer() {
        val meter = GlassFrameMeter()
        var t = 0.0
        assertFalse(meter.frame(ns(t), ns(t)))
        val verdicts =
            (1..6).map {
                t += 55
                meter.frame(ns(t), CONTINUOUS_DEMAND)
            }
        assertEquals(listOf(false, false, true, false, false, true), verdicts)
        // A healthy fling keeps its glass.
        val healthy = GlassFrameMeter()
        assertTrue((0..600).none { healthy.frame(ns(it * VSYNC), CONTINUOUS_DEMAND) })
    }

    @Test
    fun quickSwipesWithShortPausesTripInEveryRun() {
        // Five runs of ten 100 ms swipes with 100 ms pauses, a second apart, on a 55 ms software GPU. The renderer
        // draws only when input asks (no vehicles), so each swipe gets two frames and each pause none.
        val meter = GlassFrameMeter()
        for (run in 0 until 5) {
            val start = run * 3000.0
            val inputs = (0 until 10).flatMap { k -> every(VSYNC, start + k * 200.0, start + k * 200.0 + 100.0) }
            val reads = renderLoop(inputs, frameMs = 55.0)
            val tripped = trips(reads, inputs, meter)
            assertTrue("run $run: $tripped", tripped.isNotEmpty())
            assertTrue("run $run trips at ${reads[tripped.first()] - start} ms", reads[tripped.first()] - start < 600)
        }
    }

    @Test
    fun quickSwipesOnAFastGpuNeverTrip() {
        val inputs = (0 until 50).flatMap { k -> every(VSYNC, k * 200.0, k * 200.0 + 100.0) }
        for (frameMs in listOf(6.0, 16.0, 30.0)) {
            assertTrue("$frameMs ms", trips(renderLoop(inputs, frameMs), inputs).isEmpty())
        }
    }

    // --- GlassSwapRelay and GlassReveal: glass turns live only once it is on screen ---------------------------------

    @Test
    fun theRelayWaitsForTheSwapOfTheFrameThatDrew() {
        val log = ArrayList<String>()
        val events = ArrayList<Runnable>()
        val relay = GlassSwapRelay { _, mask, epoch -> log += "commit $mask@$epoch" }
        relay.queue = { events += it }
        val a = GlassSnapshot.of(1L, emptyList())

        // MapLibre's GL thread: onDrawFrame (the renderer reports), swap, then the queued events at the loop top.
        fun frame(mask: Long, epoch: Int) {
            relay.drawn(a, mask, epoch)
            log += "swap"
            while (events.isNotEmpty()) events.removeAt(0).run()
        }
        frame(1L, 0)
        assertEquals(listOf("swap", "commit 1@0"), log)
        // Steady frames queue nothing.
        log.clear()
        repeat(5) { frame(1L, 0) }
        assertEquals(List(5) { "swap" }, log)
        // A change (here a new epoch) is relayed after its swap.
        log.clear()
        frame(1L, 1)
        assertEquals(listOf("swap", "commit 1@1"), log)
        // An event the GL thread dropped is queued again by the next frame.
        log.clear()
        relay.drawn(a, 3L, 1)
        events.clear()
        frame(3L, 1)
        assertEquals(listOf("swap", "commit 3@1"), log)
    }

    @Test
    fun withoutAGlThreadTheRelayGoesOnAtOnce() {
        val commits = ArrayList<Long>()
        val relay = GlassSwapRelay { _, mask, _ -> commits += mask }
        val a = GlassSnapshot.of(1L, emptyList())
        relay.drawn(a, 1L, 0)
        assertEquals(listOf(1L), commits)
        relay.queue = { throw IllegalStateException("no renderer") }
        relay.drawn(a, 2L, 0)
        assertEquals(listOf(1L, 2L), commits)
        relay.drawn(a, 2L, 0)
        assertEquals(listOf(1L, 2L), commits)
    }

    @Test
    fun aSurfaceTurnsLiveOneUiFrameAfterItWasSwappedAndLeavesAtOnce() {
        var posted = 0
        val reveal = GlassReveal { posted++ }
        // Drawn and swapped: still frosted, one UI frame asked for.
        assertEquals(emptySet<Long>(), reveal.gate(emptySet(), setOf(1L)))
        assertEquals(1, posted)
        // More news before that frame asks for nothing more.
        assertEquals(emptySet<Long>(), reveal.gate(emptySet(), setOf(1L, 2L)))
        assertEquals(1, posted)
        // The frame: what was waiting when it was asked turns live; what came after waits for its own frame.
        assertTrue(reveal.frame())
        assertEquals(setOf(1L), reveal.gate(emptySet(), setOf(1L, 2L)))
        reveal.done()
        assertEquals(2, posted)
        assertTrue(reveal.frame())
        assertEquals(setOf(1L, 2L), reveal.gate(setOf(1L), setOf(1L, 2L)))
        reveal.done()
        assertFalse(reveal.frame())
        // Leaving and staying need no frame.
        assertEquals(setOf(2L), reveal.gate(setOf(1L, 2L), setOf(2L)))
        assertEquals(emptySet<Long>(), reveal.gate(setOf(2L), emptySet()))
        assertEquals(2, posted)
        // Cancelled (pause, release): the frame that still comes releases nothing.
        reveal.gate(emptySet(), setOf(3L))
        assertEquals(3, posted)
        reveal.cancel()
        assertFalse(reveal.pending)
        assertFalse(reveal.frame())
    }

    // --- GlassPacing: when the surfaces are frosted ------------------------------------------------------------------

    @Test
    fun aHealthyMapNeverLeavesLiveGlass() {
        val pacing = GlassPacing()
        for (t in 0L..60_000L step 16) assertFalse(pacing.moved(t))
        assertFalse(pacing.frosted)
        assertFalse(pacing.settled(60_100))
    }

    @Test
    fun aSlowVerdictFrostsUntilTheCameraRests() {
        val pacing = GlassPacing()
        assertTrue(pacing.slow(1000))
        assertTrue(pacing.frosted)
        assertFalse(pacing.moved(1100)) // already frosted
        assertEquals(50L, pacing.settleIn(1250))
        assertTrue(pacing.frosted)
        assertTrue(pacing.settleIn(1300) <= 0)
        assertTrue(pacing.settled(1300))
        assertFalse(pacing.frosted)
    }

    @Test
    fun aSecondVerdictWhileFrostedCountsOnce() {
        val pacing = GlassPacing()
        assertTrue(pacing.slow(0))
        assertFalse(pacing.slow(100))
        assertEquals(COOLDOWN_MS, pacing.cooldownMs)
    }

    @Test
    fun theCooldownFrostsRepeatSwipesAtOnceThenMeasuresAgain() {
        val pacing = GlassPacing()
        pacing.slow(1000)
        pacing.settled(1500) // cooldown until 5500
        assertTrue(pacing.moved(2000))
        assertFalse(pacing.settled(2300)) // frosted by the cooldown: does not extend it
        assertTrue(pacing.moved(3000))
        pacing.settled(3300)
        assertFalse(pacing.moved(5600)) // a reprobe on live glass
        assertFalse(pacing.frosted)
        assertTrue(pacing.slow(5800)) // still slow
        assertEquals(2 * COOLDOWN_MS, pacing.cooldownMs)
        pacing.settled(6000)
        assertTrue(pacing.moved(6000 + 2 * COOLDOWN_MS - 1))
    }

    @Test
    fun fastRepeatedSwipesStayFrostedThroughShortGaps() {
        val pacing = GlassPacing()
        pacing.slow(0)
        var restores = 0
        var lastSettle = -1L
        // Ten swipes of 150 ms with 150 ms between them, then rest; the settle check runs every millisecond.
        for (t in 0L..3500L) {
            val swipe = t % 300 < 150 && t < 3000
            if (swipe && t % 16 == 0L) pacing.moved(t)
            if (pacing.frosted && pacing.settleIn(t) <= 0) {
                pacing.settled(t)
                restores++
                lastSettle = t
            }
        }
        assertEquals(1, restores)
        assertTrue(lastSettle in 3000L..3200L)
    }

    @Test
    fun theCooldownIsBoundedAndForgivenAfterALongHealthyStretch() {
        val pacing = GlassPacing()
        var t = 0L
        val cooldowns = ArrayList<Long>()
        repeat(7) {
            assertTrue(pacing.slow(t))
            cooldowns += pacing.cooldownMs
            pacing.settled(t + 500)
            t += 500 + pacing.cooldownMs // the first motion after the cooldown is measured slow again
        }
        assertEquals(listOf(4_000L, 8_000L, 16_000L, 32_000L, 60_000L, 60_000L, 60_000L), cooldowns)
        // Over a minute of live glass since the last cooldown ended: the next verdict starts over.
        t += MAX_COOLDOWN_MS + 1
        assertTrue(pacing.slow(t))
        assertEquals(COOLDOWN_MS, pacing.cooldownMs)
    }

    @Test
    fun aPauseEndsTheEpisodeAndKeepsTheLesson() {
        val pacing = GlassPacing()
        pacing.slow(0)
        assertTrue(pacing.settled(50)) // the map stopped drawing before the camera rested
        assertFalse(pacing.frosted)
        assertTrue(pacing.moved(1000)) // the cooldown still runs: the first swipe after resuming is frosted at once
        assertFalse(pacing.settled(1300))
        assertFalse(pacing.settled(1400)) // settling twice changes nothing
    }

    // --- GlassWithdrawal: from the verdict to GL letting the glass go
    // -------------------------------------------------

    @Test
    fun theVeilHasItsTimeAndTwoFramesMoreBeforeGlLetsGo() {
        var posted = 0
        val withdrawal = GlassWithdrawal { posted++ }
        withdrawal.start(live = true)
        assertTrue(withdrawal.pending)
        assertEquals(1, posted)
        // 60 Hz UI frames while the map moves; the clock starts with the first one. 90 ms are over 100 ms in, and two
        // more frames show the finished withdrawal.
        val frames = (0..20).map { ns(1000.0 + it * VSYNC) }
        assertEquals(8, frames.indexOfFirst { withdrawal.frame(it, moving = true) })
        assertEquals(9, posted)
        assertFalse(withdrawal.pending)
        assertFalse(withdrawal.held)
        assertFalse(withdrawal.moved()) // the glass is gone already
    }

    @Test
    fun withNothingLiveOnlyTheFallbackGetsItsFrames() {
        val withdrawal = GlassWithdrawal {}
        withdrawal.start(live = false)
        assertEquals(2, (0..20).indexOfFirst { withdrawal.frame(ns(it * VSYNC), moving = true) })
    }

    @Test
    fun aRestingMapKeepsTheGlassUnderTheVeilUntilItMovesAgain() {
        var posted = 0
        val withdrawal = GlassWithdrawal { posted++ }
        withdrawal.start(live = true)
        assertFalse(withdrawal.moved()) // not complete yet: nothing to take away early
        assertTrue((0..100).none { withdrawal.frame(ns(it * VSYNC), moving = false) })
        assertTrue(withdrawal.held)
        assertFalse(withdrawal.pending)
        assertEquals(9, posted) // and no frame is asked for while it is held
        assertTrue(withdrawal.moved())
        assertFalse(withdrawal.held)
        assertFalse(withdrawal.moved())
    }

    @Test
    fun aCancelledVeilTakesNothingAwayAndTheNextOneStartsOver() {
        val withdrawal = GlassWithdrawal {}
        withdrawal.start(live = true)
        assertFalse(withdrawal.frame(ns(0.0), moving = true))
        withdrawal.cancel()
        assertFalse(withdrawal.pending)
        assertFalse(withdrawal.frame(ns(500.0), moving = true))
        assertFalse(withdrawal.held)
        assertFalse(withdrawal.moved())
        withdrawal.start(live = true)
        assertEquals(8, (0..20).indexOfFirst { withdrawal.frame(ns(10_000.0 + it * VSYNC), moving = true) })
    }

    @Test
    fun aRepeatSwipeWaitsLongerBeforeTheGlassComesBack() {
        val pacing = GlassPacing()
        pacing.slow(1000)
        assertEquals(SETTLE_MS, pacing.restIn(1000))
        pacing.settled(1300) // the cooldown runs
        assertTrue(pacing.moved(2000))
        assertEquals(REPEAT_SETTLE_MS, pacing.restIn(2000))
        assertEquals(0L, pacing.restIn(2000 + REPEAT_SETTLE_MS))
        assertEquals(SETTLE_MS, pacing.settleIn(2000))
    }

    // --- Both, as GlassLayer runs them -------------------------------------------------------------------------------

    @Test
    fun aSlowGpuFrostsEverySwipeEarlyAndRestsOnLiveGlass() {
        // Glass 55 ms a frame, 36 ms without it. A one-second pan, then twelve 400 ms swipes 300 ms apart.
        val swipes =
            listOf(0L..1000L) +
                (0 until 12).map {
                    val s = 1500L + it * 700
                    s..s + 400
                }
        val run = session(glassMs = 55, bareMs = 36, swipes = swipes)
        assertEquals(swipes.size, run.frostings)
        assertFalse(run.frostedAtRest)
        // Probes pay at most five slow glass frames; swipes in the cooldown pay one (the UI handoff).
        assertTrue(run.glassFrames.toString(), run.glassFrames.all { it <= 5 })
        assertEquals(1, run.glassFrames[1])
    }

    @Test
    fun healthyAndThirtyFpsGpusKeepLiveGlassThroughEverySwipe() {
        val swipes =
            (0 until 20).map {
                val s = it * 500L
                s..s + 350
            }
        for (glassMs in listOf(8L, 16L, 33L)) {
            val run = session(glassMs = glassMs, bareMs = glassMs, swipes = swipes)
            assertEquals("glass at $glassMs ms", 0, run.frostings)
        }
    }

    // --- Helpers -----------------------------------------------------------------------------------------------------

    private class Session(val frostings: Int, val frostedAtRest: Boolean, val glassFrames: List<Int>)

    /**
     * Swipes as GlassLayer sees them: frames back to back while the finger moves (the camera changes again within a
     * vsync of every read), [glassMs] while glass is drawn and [bareMs] once GL no longer gets it (about three UI
     * frames after the surfaces turned frosted), and a settle check when the camera rested.
     */
    private fun session(glassMs: Long, bareMs: Long, swipes: List<LongRange>): Session {
        val meter = GlassFrameMeter()
        val pacing = GlassPacing()
        var withheldAt = Long.MAX_VALUE
        var previousRead = Long.MIN_VALUE
        var frostings = 0
        var frostedAtRest = false
        val glassFrames = ArrayList<Int>()
        for (swipe in swipes) {
            var glass = 0
            var read = swipe.first
            while (read <= swipe.last) {
                val demand = if (previousRead == Long.MIN_VALUE) read else maxOf(swipe.first, previousRead + 5)
                if (pacing.moved(demand)) {
                    frostings++
                    withheldAt = demand + 50
                }
                val drawsGlass = !pacing.frosted || read < withheldAt
                if (drawsGlass) {
                    glass++
                    if (meter.frame(read * MS, demand * MS) && pacing.slow(read)) {
                        frostings++
                        withheldAt = read + 50
                    }
                } else {
                    meter.clear()
                }
                previousRead = read
                read += if (drawsGlass) glassMs else bareMs
            }
            glassFrames += glass
            val rest = previousRead + SETTLE_MS
            if (pacing.frosted && pacing.settleIn(rest) <= 0) pacing.settled(rest)
            frostedAtRest = frostedAtRest || pacing.frosted
            withheldAt = Long.MAX_VALUE
        }
        return Session(frostings, frostedAtRest, glassFrames)
    }

    /**
     * Feeds [meter] frames read at [reads] (ms) while the camera changes at [moves] (ms), stamping each frame with the
     * first change after the previous read as GlassLayer does. The indexes of the frames that gave a verdict.
     */
    private fun trips(
        reads: List<Double>,
        moves: List<Double>,
        meter: GlassFrameMeter = GlassFrameMeter(),
        previousRead: Double = Double.NEGATIVE_INFINITY,
    ): List<Int> {
        val sorted = moves.sorted()
        var m = 0
        var previous = previousRead
        val tripped = ArrayList<Int>()
        reads.forEachIndexed { i, read ->
            while (m < sorted.size && sorted[m] <= previous) m++
            val first = if (m < sorted.size && sorted[m] <= read) sorted[m] else null
            while (m < sorted.size && sorted[m] <= read) m++
            if (meter.frame(ns(read), first?.let(::ns) ?: NO_DEMAND)) tripped += i
            previous = read
        }
        return tripped
    }

    /**
     * When a renderer that takes [frameMs] a frame reads its regions, if it draws only when input asked: as soon as it
     * is free after the first input it has not drawn yet.
     */
    private fun renderLoop(inputs: List<Double>, frameMs: Double): List<Double> {
        val sorted = inputs.sorted()
        val reads = ArrayList<Double>()
        var free = Double.NEGATIVE_INFINITY
        var i = 0
        while (i < sorted.size) {
            val read = maxOf(free, sorted[i])
            reads += read
            while (i < sorted.size && sorted[i] <= read) i++
            free = read + frameMs
        }
        return reads
    }

    private fun every(step: Double, from: Double, until: Double): List<Double> {
        val out = ArrayList<Double>()
        var t = from
        while (t <= until) {
            out += t
            t += step
        }
        return out
    }

    private fun cumulative(pattern: List<Double>, cycles: Int): List<Double> {
        val out = arrayListOf(0.0)
        repeat(cycles) { for (step in pattern) out += out.last() + step }
        return out
    }

    private fun ns(ms: Double) = (ms * MS).roundToLong()
}
