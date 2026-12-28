package app.omniroute.santiago.camera

import app.omniroute.santiago.map.Platforms
import kante.v1.Mode
import kante.v1.Place
import kotlin.math.abs
import kotlin.math.max

internal enum class StopEvidence {
    SIGN,
    NEARBY,
    CONFLICT,
    UNCERTAIN,
}

internal data class StopReading(
    val place: Place,
    val evidence: StopEvidence,
    val box: ViewBox?,
    val edges: List<StopEdge>,
    val signEdge: StopEdge?,
    val side: RoadSide?,
    val alternatives: List<Place>,
    val credit: PhotoCredit? = null,
    val visuallySimilar: Boolean = false,
)

private val generic =
    setOf(
        "bahnhof",
        "hauptbahnhof",
        "station",
        "gare",
        "stazione",
        "post",
        "dorf",
        "zentrum",
        "centre",
        "centro",
        "nord",
        "sud",
        "ost",
        "west",
        "sbb",
        "cff",
        "ffs",
        "bus",
        "tram",
    )

private val canton = Regex(" (?:AG|AI|AR|BE|BL|BS|FR|GE|GL|GR|JU|LU|NE|NW|OW|SG|SH|SO|SZ|TG|TI|UR|VD|VS|ZG|ZH)$")

private val bay =
    Regex(
        "\\b(?:kante|steig|bussteig|gleis|voie|quai|binario|banchina|bay|platform|track|perron)\\s+([a-z]|\\d{1,3}[a-z]?)\\b",
    )

private data class SignWord(val text: String, val box: ViewBox, val confidence: Float)

private data class SignHit(val place: Place, val score: Float, val box: ViewBox, val name: String)

/** Keep original spelling and the row order for the indoor sign parser. Never translate camera text. */
internal fun stationSignText(readings: List<Reading>): String {
    val rows = mutableListOf<MutableList<Reading>>()
    for (item in readings.sortedBy { it.box.y }) {
        if (item.score < .7f || item.text.none(Char::isLetterOrDigit)) continue
        val row = rows.firstOrNull { group ->
            val box = group.first().box
            abs(box.y - item.box.y) <= .35f * max(box.height, item.box.height)
        }
        if (row == null) rows.add(mutableListOf(item)) else row.add(item)
    }
    return rows
        .joinToString("\n") { row ->
            row.sortedBy { it.box.left }.joinToString(" ") { it.text.trim() }
        }
        .take(512)
}

private fun List<Reading>.layout(): List<List<SignWord>> {
    val rows = mutableListOf<MutableList<Reading>>()
    for (item in sortedBy { it.box.y }) {
        if (item.score < .5f || item.box.area <= 0f) continue
        val row = rows.firstOrNull {
            val a = it.first().box
            abs(a.y - item.box.y) < max(a.height, item.box.height) * .4f && a.height / item.box.height in .45f..2.2f
        }
        if (row != null) row += item else rows += mutableListOf(item)
    }
    return rows
        .map { row ->
            row.sortedBy { it.box.left }
                .flatMap { r ->
                    words(r.text).map { SignWord(it, r.box, r.score) }
                }
        }
        .filter { it.isNotEmpty() }
}

/** Compare a stop name to runs of words on a *single* line, with punctuation and spaces folded. */
private fun signHit(place: Place, lines: List<List<SignWord>>, located: Boolean): SignHit? {
    var best: SignHit? = null
    val choices = buildList {
        add(place.name)
        add(place.name.substringAfterLast(','))
        if (located && place.distM <= 80) add(place.name.replace(canton, ""))
    }
        .distinct()
    for ((index, name) in choices.withIndex()) {
        val tokens = words(name)
        if (tokens.none { it.length >= 4 && it !in generic }) continue
        val needle = tokens.joinToString("")
        val threshold =
            when {
                !located -> .94f
                needle.length <= 5 -> 1f
                else -> .8f
            }
        for (line in lines) for (i in line.indices) {
            var text = ""
            var box = line[i].box
            var score = 1f
            for (j in i until minOf(i + tokens.size + 1, line.size)) {
                val item = line[j]
                text += item.text
                if (text.length > needle.length * 1.3f) break
                box = box.union(item.box)
                score = minOf(score, item.confidence)
                if (text.length < needle.length * .8f || score < .55f) continue
                val ratio = similarity(needle, text)
                if (ratio < threshold) continue
                // A name with its town is stronger than that stop's suffix on its own.
                val rank = ratio - (if (index == 1 && !located) .04f else 0f)
                val old = best
                if (old == null || rank > old.score || rank == old.score && box.height > old.box.height) {
                    best = SignHit(place, rank, box, needle)
                }
            }
        }
    }
    return best
}

/** Bound the sign by its name and the smaller rows immediately under it. A second poster stays out. */
private fun signPlate(name: ViewBox, readings: List<Reading>): ViewBox {
    var box = name
    for (r in readings) {
        val b = r.box
        if (
            b.height <= name.height * .9f &&
                b.top >= name.bottom - name.height * .2f &&
                b.bottom < name.bottom + 3f * name.height &&
                b.right > name.left - .3f * name.width &&
                b.left < name.right + .6f * name.width
        )
            box = box.union(b)
    }
    return box.region(-.05f, -.15f, 1.05f, 1.15f)
}

private fun observedEdge(
    edges: List<StopEdge>,
    lines: List<List<SignWord>>,
    plate: ViewBox,
    board: DepartureBoard?,
    services: List<EdgeServices>,
): StopEdge? {
    val sign = lines.map { row -> row.filter { plate.contains(it.box) && it.confidence >= .75f }.map { it.text } }
    val labels = sign.flatMap { line -> bay.findAll(line.joinToString(" ")).map { it.groupValues[1] } }.distinct()
    if (labels.size > 1) return null
    labels.singleOrNull()?.let { label ->
        return edges.singleOrNull { it.label.equals(label, ignoreCase = true) }
    }
    fun reads(destination: String) =
        variants(destination).any { name ->
            name.weight == 1f &&
                name.text.length >= 5 &&
                sign.any { row -> row.filterNot { it.any(Char::isDigit) }.joinToString("") == name.text }
        }
    // An offline destination must point unambiguously to one edge. A complete Due board
    // can add evidence or contradict it. A lone route number or letter is insufficient.
    val offline =
        services
            .filter { service -> service.destinations.any { reads(it) } }
            .map { service -> edges.getOrNull(service.edge ?: return null) ?: return null }
    val live =
        if (board?.complete == true) {
            board.response.dueList
                .filter { !it.cancelled && it.pickup && reads(it.headsign) }
                .map { edges.departure(it) ?: return null }
        } else emptyList()
    return (offline + live).distinct().singleOrNull()
}

/** Camera text remains local. Name and bay searches use the PLF2 table bundled with the APK. */
internal class StopReader(private val platforms: Platforms, private val references: StopReferences? = null) {
    fun scan(
        text: List<Reading>,
        fix: CameraFix?,
        heading: Float?,
        board: DepartureBoard?,
        wanted: String? = null,
        still: Boolean = false,
    ): StopReading? {
        val origin = fix?.position
        val nearby = if (origin != null) platforms.stops("", origin, 48).filter { it.distM <= 500 } else emptyList()
        val local = nearby.map { it.id }.toSet()
        val lines = text.layout()
        val heights = text.filter { it.score >= .65f && it.text.any(Char::isLetter) }.map { it.box.height }.sorted()
        val median = heights.getOrNull(heights.size / 2) ?: 0f
        val largest = heights.lastOrNull() ?: 0f
        val hits =
            nearby
                .filter { it.distM <= max(120f, (fix?.accuracy ?: 0f) + 50f) }
                .mapNotNull { signHit(it, lines, located = true) }
        val ordered = hits.sortedByDescending { it.box.height }
        val tall =
            ordered.firstOrNull()?.takeIf { hit ->
                val runner = ordered.drop(1).firstOrNull { it.name != hit.name }
                runner == null || hit.box.height >= 1.25f * runner.box.height
            }
        val nearest = hits.minByOrNull { it.place.distM }
        val best =
            (tall ?: nearest)?.takeIf { hit ->
                heights.size < 4 || hit.box.height >= 1.15f * median || hit.box.height >= .85f * largest
            }

        // A large, clearly read *different* stop outweighs a destination in the small print.
        val remote =
            lines
                .flatten()
                .filter { w ->
                    w.text.length >= 4 &&
                        w.text !in generic &&
                        w.confidence >= .8f &&
                        w.box.height >= max(1.25f * (best?.box?.height ?: 0f), minOf(median * 1.25f, largest * .85f))
                }
                .sortedByDescending { it.box.height }
                .map { it.text }
                .distinct()
                .take(4)
                .flatMap { query -> platforms.stops(query, origin, 24) }
                .distinctBy { it.id }
                .filter { it.id !in local }
                .mapNotNull { signHit(it, lines, located = false) }
                .filter {
                    it.box.height >= max(1.25f * (best?.box?.height ?: 0f), minOf(median * 1.25f, largest * .85f))
                }
                .sortedByDescending { it.box.height * it.score }
        val far =
            remote.firstOrNull()?.takeIf { hit ->
                hits.isEmpty() &&
                    hit.score >= .95f &&
                    hit.box.height >= largest * .9f &&
                    // An oversized line number above a destination is usually a vehicle display.
                    text.none {
                        it.score >= .5f &&
                            it.box.height >= 2f * hit.box.height &&
                            it.text.isNotBlank() &&
                            it.text.trim().all(Char::isDigit)
                    } &&
                    text.any { it.score >= .85f && words(it.text).joinToString("") == hit.name } &&
                    text.none {
                        it.score >= .8f &&
                            it.box.height >= .85f * hit.box.height &&
                            it.text.count(Char::isLetter) >= 4 &&
                            words(it.text).joinToString("") != hit.name
                    } &&
                    remote.drop(1).none { it.score >= hit.score - .03f && it.box.height >= .8f * hit.box.height }
            }
        val chosen = far ?: best
        val target = wanted?.let { platforms.stop(it) }
        val place = chosen?.place ?: target ?: nearby.firstOrNull() ?: remote.firstOrNull()?.place ?: return null
        val evidence =
            when {
                far != null && origin != null && place.distM > 500 -> StopEvidence.CONFLICT
                far != null && origin == null && (far.score < 1f || remote.size > 1) -> StopEvidence.UNCERTAIN
                chosen != null -> StopEvidence.SIGN
                place.id in local -> StopEvidence.NEARBY
                else -> StopEvidence.UNCERTAIN
            }
        val plate = chosen?.let { signPlate(it.box, text) }
        val edges = platforms.stopEdges(place)
        val refs = if (evidence == StopEvidence.SIGN) runCatching { references?.lookup(place) }.getOrNull() else null
        val seen =
            if (plate != null && evidence == StopEvidence.SIGN) {
                observedEdge(edges, lines, plate, board?.takeIf { it.stationId == place.id }, refs?.services.orEmpty())
            } else null
        val mode = place.modesList.firstOrNull() ?: Mode.MODE_UNSPECIFIED
        val side = if (still || evidence == StopEvidence.CONFLICT) null else roadSide(mode, edges, fix, heading, seen)
        val alternatives = (nearby + remote.map { it.place }).filter { it.id != place.id }.take(5)
        val credit =
            refs?.images?.firstOrNull { it.credit.localThumbnail != null }?.credit
                ?: refs?.images?.firstOrNull()?.credit
        return StopReading(place, evidence, plate, edges, seen, side, alternatives, credit)
    }
}
