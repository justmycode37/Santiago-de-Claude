package app.omniroute.santiago.camera

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

internal data class VehicleLabel(
    val box: ViewBox,
    val names: List<Display>,
    val verdict: Verdict,
    val raw: String = "",
    val observations: Int = 0,
    val confidence: Float = 0f,
)

private data class Sample(
    val at: Long,
    val detection: Detection,
    val text: List<Reading>,
    val vote: Observation,
)

/**
 * Both detectors read the very same camera image on one worker. Only associate boxes across consecutive detections. A
 * lost or disputed identity never transfers its label to another box.
 */
internal class VehicleTracker {
    private class Track(var detection: Detection, var at: Long) {
        val box
            get() = detection.box

        var readAt = -1L
        var raw = ""
        var latest: Sample? = null
        var previous: Sample? = null
        var contradiction: Sample? = null
        var disputed = false
        var needsConfirmation = false

        fun forget() {
            latest = null
            previous = null
            contradiction = null
            raw = ""
            readAt = -1L
            needsConfirmation = true
        }

        fun record(sample: Sample) {
            val last = latest
            if (last != null && sample.at - last.at < 120) return
            if (last != null && !last.vote.agrees(sample.vote)) {
                val contrary = contradiction
                if (contrary == null || !contrary.vote.agrees(sample.vote)) {
                    contradiction = sample
                    return
                }
                previous = contrary.takeIf { sample.at - it.at in 120..6_000 }
            } else if (last != null && sample.at - last.at <= 6_000) {
                previous = last
            } else previous = null
            latest = sample
            contradiction = null
        }
    }

    private var tracks = emptyList<Track>()
    private var board: DepartureBoard? = null
    private var lastHeading: Float? = null

    fun reset() {
        tracks = emptyList()
        board = null
        lastHeading = null
    }

    fun detect(now: Long, heading: Float?, detections: List<Detection>, current: DepartureBoard?) {
        val was = lastHeading
        if (heading != null && was != null && abs(turn(heading, was)) > 12f) reset()
        lastHeading = heading
        val before = tracks.filter { now - it.at in 0L..1_200L }
        val similarity = before.map { old -> detections.map { old.box.iou(it.box) } }
        val previous = before.map { it.box }
        val assigned = mutableSetOf<Int>()
        val origin = mutableMapOf<Track, ViewBox>()
        tracks = detections.mapIndexed { j, item ->
            val i = before.indices.maxByOrNull { similarity[it][j] }
            if (i == null || i in assigned || similarity[i][j] < .2f) return@mapIndexed Track(item, now)
            val score = similarity[i][j]
            val rival = max(.2f, score * .7f)
            val old = before[i]
            val contested =
                before.indices.any { it != i && similarity[it][j] >= rival } ||
                    detections.indices.any { it != j && similarity[i][it] >= rival }
            if (contested || jumps(old.box, item.box, now - old.at)) {
                return@mapIndexed Track(item, now).apply { needsConfirmation = true }
            }
            assigned.add(i)
            origin[old] = old.box
            old.detection = item
            old.at = now
            old.disputed = false
            old
        }
        for ((i, track) in tracks.withIndex()) {
            val a = track.box
            // A neighbouring box vanished into this one.
            if (previous.indices.any { it !in assigned && previous[it].intersection(a) > previous[it].area * .6f }) {
                track.forget()
            }
            for (other in tracks.drop(i + 1)) {
                val b = other.box
                val overlap = a.intersection(b)
                if (overlap <= 0f) continue
                val priorA = origin[track]
                val priorB = origin[other]
                val crossed = priorA != null && priorB != null && (a.x - b.x) * (priorA.x - priorB.x) < 0f
                val contains = overlap >= .8f * min(a.area, b.area) && overlap >= .05f * max(a.area, b.area)
                if (crossed || contains || a.iou(b) >= .3f) {
                    track.disputed = true
                    other.disputed = true
                    track.forget()
                    other.forget()
                }
            }
        }
        if (current !== board) {
            // Re-score the original text after a refresh. The new board may contain a rival service.
            for (track in tracks) {
                val samples = listOfNotNull(track.previous, track.latest)
                if (samples.isEmpty()) continue
                val disputed = track.contradiction != null
                val needsConfirmation = track.needsConfirmation
                track.forget()
                track.needsConfirmation = disputed || needsConfirmation
                if (!disputed)
                    for (sample in samples) {
                        val vote = observe(sample.at, sample.detection, sample.text, current) ?: continue
                        if (vote.agrees(sample.vote)) track.record(sample.copy(vote = vote))
                    }
            }
            board = current
        }
    }

    /** Prioritise unread vehicles, then revisit known displays to catch a changed destination. */
    fun target(now: Long): ViewBox? =
        tracks
            .asSequence()
            .filter {
                !it.disputed &&
                    (it.readAt < 0 ||
                        now - it.readAt >= if (it.previous != null && it.contradiction == null) 1_500 else 260)
            }
            .minWithOrNull(compareBy<Track>({ it.readAt }, { -it.box.area }))
            ?.box
            ?.region(-.06f, -.06f, 1.06f, .72f)

    fun read(region: ViewBox, text: List<Reading>) {
        for (track in tracks) {
            if (track.disputed || !region.contains(track.box.region(.1f, .05f, .9f, .5f))) continue
            if (track.readAt >= 0L && track.at - track.readAt < 120) continue
            track.readAt = track.at
            track.raw = ""
            val others = tracks.filter { it !== track }.map { it.box }
            val own = displayReadings(track.box, others, text)
            if (own.isEmpty()) continue
            if (splitDisplay(own, track.detection, board)) {
                track.forget()
                continue
            }
            track.raw = own.filter { it.score >= .8f }.sortedBy { it.box.left }.joinToString(" ") { it.text }.take(64)
            val result = observe(track.at, track.detection, own, board) ?: continue
            if (result.confidence >= .35f) track.record(Sample(track.at, track.detection, own, result))
        }
    }

    fun labels(now: Long): List<VehicleLabel> {
        val labels = tracks.mapNotNull { track ->
            if (track.disputed || now - track.at !in 0L..1_200L || track.contradiction != null) return@mapNotNull null
            val vote = track.latest?.vote
            val remembered = track.previous != null || (vote?.confidence ?: 0f) >= .8f
            if (vote == null || now - vote.at > (if (remembered && board?.complete == true) 20_000 else 8_000)) {
                if (track.raw.isBlank() || now - track.readAt > 900) return@mapNotNull null
                return@mapNotNull VehicleLabel(track.box, emptyList(), Verdict.DISPLAY, track.raw)
            }
            val color =
                if (track.needsConfirmation && track.previous == null) Verdict.DISPLAY
                else vote.verdict(board, now, repeated = track.previous != null)
            if (vote.closed && color != Verdict.CLOSED) return@mapNotNull null
            VehicleLabel(
                track.box,
                vote.names,
                color,
                observations = if (track.previous == null) 1 else 2,
                confidence = vote.confidence,
            )
        }
        if (labels.count { it.verdict == Verdict.YOURS } <= 1) return labels
        return labels.map { if (it.verdict == Verdict.YOURS) it.copy(verdict = Verdict.DISPLAY) else it }
    }
}

private fun splitDisplay(items: List<Reading>, detection: Detection, board: DepartureBoard?): Boolean {
    if (items.size < 2 || board == null) return false
    val sorted = items.sortedBy { it.box.left }
    var right = sorted.first().box.right
    for (i in 1 until sorted.size) {
        if (
            sorted[i].box.left - right > .12f * detection.box.width &&
                observe(0L, detection, sorted.take(i), board) != null &&
                observe(0L, detection, sorted.drop(i), board) != null
        )
            return true
        right = max(right, sorted[i].box.right)
    }
    return false
}

private fun jumps(before: ViewBox, after: ViewBox, elapsed: Long): Boolean {
    // From the same labelled passes as AR_LIMITS in apps/web/src/artrack.ts.
    val index = (elapsed / 200L).toInt().coerceIn(1, 5) - 1
    fun ratio(a: Float, b: Float) = max(a, b) / min(a, b)
    return ratio(before.width, after.width) > widthLimit[index] ||
        ratio(before.height, after.height) > heightLimit[index]
}

private val widthLimit = floatArrayOf(1.66f, 1.76f, 1.99f, 2.37f, 2.78f)
private val heightLimit = floatArrayOf(1.31f, 1.42f, 1.61f, 1.77f, 2f)

internal fun turn(to: Float, from: Float) = ((to - from + 540f) % 360f) - 180f
