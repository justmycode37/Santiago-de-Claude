package app.omniroute.santiago.examples

import app.omniroute.santiago.community.repoRoot
import java.io.File
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import kante.v1.HeldJourney
import kante.v1.PlanRequest
import kante.v1.PlanResponse
import kante.v1.RefreshResponse
import kante.v1.Trip
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals

/**
 * The example trips every app must show alike (shared/example-trips/README.md), as tools/example-trips/shown.mts reads
 * them.
 */
internal class ExampleTrip(folder: File) {
    val name: String = folder.name
    val json = JSONObject(File(folder, "example.json").readText())
    val now = seconds(json.getString("now"))
    val asked = files(folder, "question") { PlanRequest.parseFrom(it) }
    val answers = files(folder, "answer") { PlanResponse.parseFrom(it) }
    val news = files(folder, "news") { Trip.parseFrom(it) }
    /** What the engine says of all trips of the first answer with this news. */
    val fresh = files(folder, "fresh") { RefreshResponse.parseFrom(it) }

    /** The stored answer for some of these trips, with the news. */
    fun answered(asked: List<HeldJourney>): RefreshResponse {
        fun rides(of: List<Triple<String, Int, Int>>) = of.joinToString { "${it.first} ${it.second} ${it.third}" }
        val stored = answers.flatMap { it.journeysList }
        val all = stored.map { j ->
            rides(
                j.legsList.filter { it.hasRide() }.map { Triple(it.ride.tripId, it.ride.from.seq, it.ride.to.seq) },
            )
        }
        val answer = RefreshResponse.newBuilder().addAllTrips(news).setRealtime(true)
        for (j in asked) {
            val i =
                all.indexOf(
                    rides(
                        j.legsList
                            .filter { it.hasRide() }
                            .map { Triple(it.ride.tripId, it.ride.fromSeq, it.ride.toSeq) },
                    ),
                )
            // (what is measured here stays here: each walk is asked with as it came)
            assertEquals(
                stored[i].legsList.map { Triple(it.walk.dep, it.walk.durationS, it.walk.distanceM) },
                j.legsList.map { Triple(it.walk.dep, it.walk.durationS, it.walk.distanceM) },
            )
            answer.addSaid(fresh.single().getSaid(i))
        }
        return answer.build()
    }

    val refused = File(folder, "refused.json").takeIf { it.isFile }?.let { JSONObject(it.readText()) }

    fun shows(): Any? {
        check(!json.has("own") && !json.has("differs")) { "$name: only shared expectations are allowed" }
        return plain(json.getJSONObject("shows"))
    }

    private fun <T> files(folder: File, kind: String, read: (ByteArray) -> T): List<T> =
        generateSequence(1) { it + 1 }
            .map { File(folder, "$kind-$it.bin") }
            .takeWhile { it.isFile }
            .map { read(it.readBytes()) }
            .toList()

    companion object {
        private val clock = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm")
        /** (never skipped: without the files there is no test) */
        val folder =
            File(checkNotNull(repoRoot()) { "the repository's own files are not found" }, "shared/example-trips")
        val made: List<String> = JSONObject(File(folder, "made.json").readText()).getJSONArray("examples").strings()
        val all: List<ExampleTrip> =
            folder.listFiles().orEmpty().filter { it.isDirectory }.sortedBy { it.name }.map(::ExampleTrip)

        fun seconds(text: String): Int =
            LocalDateTime.parse(text, clock).atZone(ZoneId.of("Europe/Zurich")).toEpochSecond().toInt()
    }
}

internal fun JSONArray.objects(): List<JSONObject> = (0 until length()).map { getJSONObject(it) }

internal fun JSONArray.strings(): List<String> = (0 until length()).map { getString(it) }

/** As maps, lists, texts and numbers. */
internal fun plain(x: Any?): Any? =
    when (x) {
        null,
        JSONObject.NULL -> null
        is JSONObject -> linkedMapOf<String, Any?>().apply { for (k in x.keys()) put(k, plain(x.get(k))) }
        is JSONArray -> (0 until x.length()).mapTo(mutableListOf()) { plain(x.get(it)) }
        else -> x
    }

/** "trips.0.late: 3 | nothing", for each place where [must] and [is] differ. */
internal fun differences(must: Any?, shown: Any?, where: String = ""): List<String> =
    when {
        must is Map<*, *> && shown is Map<*, *> ->
            (must.keys + shown.keys).flatMap { differences(must[it], shown[it], "$where.$it") }
        must is List<*> && shown is List<*> ->
            (0 until maxOf(must.size, shown.size)).flatMap {
                differences(must.getOrNull(it), shown.getOrNull(it), "$where.$it")
            }
        must == shown -> emptyList()
        else -> listOf("${where.removePrefix(".")}: ${text(must)} | ${text(shown)}")
    }

private fun text(x: Any?): String = if (x == null) "nothing" else json(x).toString()

internal fun json(x: Any?): Any =
    when (x) {
        null -> JSONObject.NULL
        is Map<*, *> -> JSONObject().apply { for ((k, v) in x) put(k.toString(), json(v)) }
        is List<*> -> JSONArray().apply { for (v in x) put(json(v)) }
        is String -> x
        else -> x
    }
