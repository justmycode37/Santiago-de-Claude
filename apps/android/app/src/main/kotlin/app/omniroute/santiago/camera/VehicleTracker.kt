package app.omniroute.santiago.camera

import java.io.Closeable
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import org.json.JSONArray
import org.json.JSONObject

internal data class VehicleLabel(
    val box: ViewBox,
    val names: List<Display>,
    val verdict: Verdict,
    val raw: String = "",
    val observations: Int = 0,
    val confidence: Float = 0f,
)

/** [seen]: the text on the display, as the shared rules gave it, to be compared again with the next board. */
private data class Sample(val at: Long, val seen: JSONObject, val vote: Observation)

/**
 * Both detectors read the very same camera image on one worker. Only associate boxes across consecutive detections. A
 * lost or disputed identity never transfers its label to another box.
 */
internal class VehicleTracker : Closeable {
    private val sight = Sight()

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

        /** How many pictures in a row said what [latest] says, and since when. */
        var pictures = 0
        var since = 0L

        /** Sure enough to outlast pictures that say nothing. */
        val remembered
            get() = previous != null || (latest?.vote?.confidence ?: 0f) >= .8f

        fun forget() {
            latest = null
            previous = null
            contradiction = null
            pictures = 0
            raw = ""
            readAt = -1L
            needsConfirmation = true
        }

        fun record(sample: Sample) {
            val last = latest
            if (sample.vote.unlisted && last == null) return
            if (last != null && sample.at - last.at < 120) return
            if (last != null && !last.vote.agrees(sample.vote)) {
                val contrary = contradiction
                if (contrary == null || !contrary.vote.agrees(sample.vote)) {
                    contradiction = sample
                    return
                }
                if (sample.vote.unlisted) return forget()
                previous = contrary.takeIf { sample.at - it.at in 120..6_000 }
                pictures = 1
                since = contrary.at
            } else previous = last?.takeIf { sample.at - it.at <= 6_000 }
            if (previous == null) {
                pictures = 0
                since = sample.at
            }
            pictures++
            latest = sample
            contradiction = null
        }
    }

    private var tracks = emptyList<Track>()
    private var displays: Displays? = null
    private var lastHeading: Float? = null

    fun reset() {
        tracks = emptyList()
        lastHeading = null
    }

    /** What the library keeps for it is freed. It can be used again. */
    override fun close() {
        reset()
        displays = null
        sight.close()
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
        if (displays == null || current !== displays?.board) {
            val shown = Displays(current, sight)
            // Re-score the original text after a refresh. The new board may contain a rival service.
            for (track in tracks) {
                val samples = listOfNotNull(track.previous, track.latest)
                if (samples.isEmpty()) continue
                val disputed = track.contradiction != null
                val needsConfirmation = track.needsConfirmation
                val pictures = track.pictures
                val since = track.since
                track.forget()
                track.needsConfirmation = disputed || needsConfirmation
                if (!disputed)
                    for (sample in samples) {
                        val vote = shown.compare(sample.at, sample.seen) ?: continue
                        if (vote.agrees(sample.vote)) track.record(sample.copy(vote = vote))
                    }
                // (the pictures before these two said the same)
                if (track.pictures == samples.size) {
                    track.pictures = pictures
                    track.since = since
                }
            }
            displays = shown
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
        val shown = displays ?: return
        val texts = text.json()
        for (track in tracks) {
            if (track.disputed || !region.contains(track.box.region(.1f, .05f, .9f, .5f))) continue
            if (track.readAt >= 0L && track.at - track.readAt < 120) continue
            track.readAt = track.at
            track.raw = ""
            val others = JSONArray()
            for (other in tracks) if (other !== track) others.put(other.box.json())
            val vehicle = track.box.json()
            val question = JSONObject().put("texts", texts).put("vehicle", vehicle).put("others", others)
            val seen = sight.ask("display", question.put("score", track.detection.score.toDouble())) ?: continue
            val own = seen.getJSONArray("texts").each { getJSONArray(it) }.sortedBy { it.getDouble(LEFT) }
            if (own.isEmpty()) continue
            if (splitDisplay(own, track, shown, seen)) {
                track.forget()
                continue
            }
            track.raw = own.filter { it.getDouble(SCORE) >= .8 }.joinToString(" ") { it.getString(TEXT) }.take(64)
            val result = shown.compare(track.at, seen) ?: continue
            if (result.unlisted && track.latest?.vote?.closed == true) continue
            if (result.unlisted || result.confidence >= .35f) track.record(Sample(track.at, seen, result))
        }
    }

    fun labels(now: Long): List<VehicleLabel> {
        val labels = tracks.mapNotNull { track ->
            if (track.disputed || now - track.at !in 0L..1_200L || track.contradiction != null) return@mapNotNull null
            val vote = track.latest?.vote
            if (
                vote == null ||
                    now - vote.at > (if (track.remembered && displays?.board?.complete == true) 20_000 else 8_000)
            ) {
                if (track.raw.isBlank() || now - track.readAt > 900) return@mapNotNull null
                return@mapNotNull VehicleLabel(track.box, emptyList(), Verdict.DISPLAY, track.raw)
            }
            val color =
                if (track.needsConfirmation && track.previous == null) Verdict.DISPLAY
                else vote.verdict(displays, now, track.pictures, vote.at - track.since)
            if (vote.closed && color != Verdict.CLOSED) return@mapNotNull null
            if (vote.endsUnlisted && color != Verdict.SHORT_TURN) return@mapNotNull null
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

    /** Two displays side by side in one box, each of which names something: whose they are is not known. */
    private fun splitDisplay(sorted: List<JSONArray>, track: Track, shown: Displays, seen: JSONObject): Boolean {
        fun names(part: List<JSONArray>) =
            shown
                .compare(track.at, JSONObject().put("texts", JSONArray(part)).put("quality", seen.get("quality")))
                ?.unlisted == false
        var right = 0.0
        for ((i, text) in sorted.withIndex()) {
            val left = text.getDouble(LEFT)
            if (i > 0 && left - right > .12 * track.box.width && names(sorted.take(i)) && names(sorted.drop(i)))
                return true
            right = max(right, left + text.getDouble(WIDTH))
        }
        return false
    }
}

// A text as the shared rules give it (docs/ar-matching.md): text, how sure, x, y, width, height.
private const val TEXT = 0
private const val SCORE = 1
private const val LEFT = 2
private const val WIDTH = 4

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
