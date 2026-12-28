package app.omniroute.santiago.camera

import kante.v1.Due
import kante.v1.DueResponse
import kante.v1.RideLeg
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

internal const val BOARD_TTL = 40_000L

private fun Due.display() = Display(line.name, headsign)

private fun Due.isRun(ride: RideLeg) =
    tripId.isNotBlank() &&
        tripId == ride.tripId &&
        serviceDate.isNotBlank() &&
        serviceDate == ride.serviceDate &&
        seq == ride.from.seq

/** Bind a departure to the right visit on a loop, even when the trip and day match twice. */
internal class DepartureBoard(
    val response: DueResponse,
    val receivedAt: Long,
    val ride: RideLeg?,
    val stationId: String? = ride?.from?.quay?.stationId,
    private val through: Boolean = false,
) {
    val planned = ride?.let { r -> response.dueList.firstOrNull { it.isRun(r) } }
    val expected = ride?.let { r ->
        planned?.display()?.takeIf { it.valid } ?: Display(r.line.name, r.headsign).takeIf { it.valid }
    }
    private val runs = response.dueList.filterNot { it.cancelled }.map { it to it.display() }
    private val stopsBefore =
        ride?.intermediateList.orEmpty().map { Display(ride?.line?.name.orEmpty(), it.quay.stationName) }
    val candidates = (listOfNotNull(expected) + runs.map { it.second }).filter { it.valid }.distinctBy { it.key }
    val complete
        get() = response.complete && !response.truncated

    fun fresh(now: Long) = now - receivedAt in 0 until BOARD_TTL

    /** Include departed runs. The vehicle visible outside may already be marked departed by the timetable. */
    fun canBoard(display: Display): Boolean {
        val target = ride ?: return false
        if (
            !complete ||
                target.cancelled ||
                target.from.skipped ||
                (!through && target.to.skipped) ||
                planned?.cancelled == true ||
                expected?.same(display) != true
        )
            return false
        val same = runs.filter { it.second.same(display) }
        return same.isNotEmpty() &&
            same.all { (run, _) ->
                // Due serves_to only covers this trip id. A lookalike terminating at the service
                // boundary cannot stand in for the vehicle that continues with you still aboard.
                run.pickup &&
                    run.hasDep() &&
                    (!through || run.isRun(target)) &&
                    (if (run.hasServesTo()) run.servesTo else run.isRun(target))
            }
    }

    fun shortTurn(display: Display) = stopsBefore.any { it.same(display) }

    fun listed(display: Display) = runs.any { it.second.same(display) }
}

internal enum class Verdict {
    DISPLAY,
    YOURS,
    OTHER,
    SHORT_TURN,
    CLOSED,
}

/** One independent display observation. Its confidence never includes the departure time. */
internal data class Observation(
    val at: Long,
    val names: List<Display>,
    val confidence: Float,
    val closed: Boolean = false,
) {
    fun agrees(other: Observation) =
        closed == other.closed && names.size == other.names.size && names.all { a -> other.names.any { a.same(it) } }

    fun verdict(board: DepartureBoard?, now: Long, repeated: Boolean): Verdict {
        if (board == null || !board.fresh(now) || board.expected == null) return Verdict.DISPLAY
        if (closed) return if (repeated) Verdict.CLOSED else Verdict.DISPLAY
        val name = names.singleOrNull()
        if (name != null && (repeated || confidence >= .6f) && board.canBoard(name)) return Verdict.YOURS
        if (!repeated || names.isEmpty() || names.any { it.same(board.expected) }) return Verdict.DISPLAY
        if (name != null && board.shortTurn(name)) return Verdict.SHORT_TURN
        return if (names.all { board.listed(it) }) Verdict.OTHER else Verdict.DISPLAY
    }
}

private val outOfService =
    listOf(
        "ausser betrieb",
        "nicht einsteigen",
        "dienstfahrt",
        "extrafahrt",
        "out of service",
        "not in service",
        "hors service",
        "ne pas monter",
        "fuori servizio",
        "non salire",
        "depot",
        "garage",
    )
private val routeToken = Regex("[a-z]{0,2}\\d{1,3}[a-z]?")
private val ignored =
    setOf("bernmobil", "hybrid", "postauto", "sbb", "bls", "vbz", "bvb", "tpg", "tl", "rbs", "linie", "line", "ligne")
private val via = setOf("via", "uber", "vla", "vio", "ia", "va", "ria", "wia")

private data class Window(val text: String, val weight: Float, val confidence: Float)

/** Rejoin adjacent boxes on the same row while keeping the individual words as alternatives. */
private fun displayWindows(readings: List<Reading>, routes: MutableSet<String>): Collection<Window> {
    val tallest = readings.filter { r -> r.text.any(Char::isLetter) }.maxOfOrNull { it.box.height } ?: 0f
    val rows = mutableListOf<MutableList<Reading>>()
    for (item in readings.sortedBy { it.box.y }) {
        val row = rows.firstOrNull {
            val other = it.first().box
            val ratio = item.box.height / other.height
            ratio in .45f..2.2f && abs(item.box.y - other.y) <= .35f * max(item.box.height, other.height)
        }
        if (row == null) rows.add(mutableListOf(item)) else row.add(item)
    }
    val output = mutableMapOf<String, Window>()
    fun row(text: String, height: Float, confidence: Float) {
        val tokens = words(text).filterNot { it in ignored }
        val destinations = tokens.filterNot { word ->
            val route = routeToken.matches(word)
            if (route && word.firstOrNull { it.isDigit() } != '0') routes.add(lineKey(word))
            route
        }
        val isVia = destinations.firstOrNull() in via
        val weight = (if (height >= tallest * .75f) 1f else .8f) * (if (isVia) .7f else 1f)
        for (i in (if (isVia) 1 else 0) until destinations.size) {
            var candidate = ""
            for (j in i until min(i + 6, destinations.size)) {
                candidate += destinations[j]
                if (candidate.length > 48) break
                val existing = output[candidate]
                if (
                    existing == null ||
                        weight > existing.weight ||
                        weight == existing.weight && existing.confidence < confidence
                ) {
                    output[candidate] = Window(candidate, weight, confidence)
                }
            }
        }
    }
    for (group in rows) {
        if (group.size > 1) {
            row(
                group.sortedBy { it.box.x }.joinToString(" ") { it.text },
                group.maxOf { it.box.height },
                group.minOf { it.score },
            )
        }
        for (item in group) row(item.text, item.box.height, item.score)
    }
    return output.values
}

private data class Fit(val name: Display, val destination: Float, val number: Float, val ocr: Float) {
    val total
        get() = number + destination

    val accepted
        get() = number >= 0f && destination >= if (number > 0f) .7f else .8f

    fun confidence(margin: Float): Float {
        val line =
            when (number) {
                .6f -> 1f
                .45f -> .85f
                else -> .7f
            }
        return destination * line * (.5f + margin.coerceIn(0f, .5f)) * (.6f + .4f * ocr)
    }
}

private fun fit(name: Display, windows: Collection<Window>, routes: Set<String>): Fit {
    var best = 0f
    var score = 0f
    for (variant in name.names) for (window in windows) {
        val a = variant.text
        val b = window.text
        val weight = variant.weight * window.weight
        if (min(a.length, b.length) * weight <= max(a.length, b.length) * best) continue
        val value = similarity(a, b, led = true) * weight
        if (value > best) {
            best = value
            score = window.confidence
        }
    }
    val route = name.route
    val number =
        when {
            routes.isEmpty() -> 0f
            route in routes -> .6f
            routes.any { similarity(route, it, led = true) == 1f } -> .45f
            routes.any { route.startsWith(it) || route.endsWith(it) } -> 0f
            else -> -.6f
        }
    return Fit(name, best, number, score)
}

private fun ViewBox.covers(x: Float, y: Float) = x in left..right && y in top..bottom

/** Read only the top part of this vehicle, excluding letters shared by overlapping detections. */
internal fun displayReadings(vehicle: ViewBox, others: List<ViewBox>, text: List<Reading>) =
    text
        .filter { item ->
            val box = item.box
            item.score >= .3f &&
                box.area > 0f &&
                vehicle.covers(box.x, box.y) &&
                box.y < vehicle.top + .65f * vehicle.height &&
                others.none { it.covers(box.x, box.y) }
        }
        .take(24)

/** Compare all services before choosing a name. Unknown words alone can never make a red label. */
internal fun observe(
    at: Long,
    detection: Detection,
    readings: List<Reading>,
    board: DepartureBoard?,
): Observation? {
    if (readings.isEmpty()) return null
    val closed = readings.firstOrNull { item ->
        if (item.score < .7f || !detection.box.contains(item.box)) return@firstOrNull false
        val value = words(item.text).joinToString(" ")
        outOfService.any { value == it || it.contains(' ') && value.contains(it) }
    }
    if (closed != null) return Observation(at, emptyList(), closed.score, closed = true)
    if (board == null || board.candidates.isEmpty()) return null

    val routes = mutableSetOf<String>()
    val windows = displayWindows(readings, routes)
    if (windows.none { it.text.length >= 3 }) return null
    val fits = board.candidates.map { fit(it, windows, routes) }.sortedByDescending { it.total }
    val top = fits.first()
    val own = board.expected
    if (!top.accepted) {
        // A short turn not normally listed on the board may be explicit on the vehicle.
        if (own != null && routes.singleOrNull() == own.route) {
            val short =
                board.ride
                    ?.intermediateList
                    .orEmpty()
                    .map { Display(own.line, it.quay.stationName) }
                    .singleOrNull { name ->
                        windows.any { w ->
                            w.confidence >= .8f &&
                                w.weight == 1f &&
                                name.names.any { it.weight == 1f && it.text == w.text }
                        }
                    }
            if (short != null) return Observation(at, listOf(short), .8f)
        }
        return null
    }
    val runner = fits.drop(1).firstOrNull { !it.name.same(top.name) }
    val margin = top.total - (runner?.total ?: 0f)
    val quality = (.7f + .3f * min(1f, detection.score / .6f)) * (.8f + .2f * min(1f, detection.box.height / .3f))
    if (margin >= .25f) {
        // A lone board entry needs explicit route and destination evidence.
        if (runner == null && (top.number != .6f || top.destination < .85f)) return null
        return Observation(at, listOf(top.name), top.confidence(margin) * quality)
    }

    // A clear name may fit two or three *other* departures. All must exclude the planned one.
    val planned = fits.firstOrNull { own != null && it.name.same(own) } ?: return null
    if (planned.destination >= .5f || planned.number > 0f || top.total - planned.total < .25f) return null
    val close = mutableListOf<Display>()
    for (fit in fits.takeWhile { top.total - it.total < .25f }) {
        if (own != null && fit.name.same(own)) return null
        if (close.none { it.same(fit.name) }) close.add(fit.name)
    }
    if (close.size > 3) return null
    return Observation(at, close, top.confidence(.5f) * quality)
}
