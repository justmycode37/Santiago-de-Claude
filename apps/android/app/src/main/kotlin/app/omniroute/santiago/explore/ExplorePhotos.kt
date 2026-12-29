package app.omniroute.santiago.explore

import java.net.URLEncoder
import java.time.LocalDate
import org.json.JSONArray
import org.json.JSONObject

internal data class Photo(
    val name: String,
    val author: String,
    val page: String,
    val licence: String,
    val licenceUrl: String,
    val season: String,
    val x: Float,
    val y: Float,
    val example: Boolean,
) {
    val file
        get() = "public/explore/photos/$name-480.jpg"
}

internal class Photos(json: String) {
    private val source = runCatching { JSONObject(json) }.getOrNull()
    private val names = Regex("[a-z0-9-]+")
    private val places = read("places")
    private val examples = read("activities")
    val credits = (places.values + examples.values).flatten().distinctBy { it.name }.sortedBy { it.author }

    private fun read(section: String): Map<String, List<Photo>> {
        val group = source?.optJSONObject(section) ?: return emptyMap()
        return group.keys().asSequence().associateWith { key ->
            val photos = group.optJSONArray(key) ?: JSONArray()
            (0 until photos.length()).mapNotNull { i ->
                val p = photos.optJSONObject(i) ?: return@mapNotNull null
                val name = p.optString("name")
                val author = p.optString("author")
                val licence = p.optString("licence")
                val commons = p.optString("commons")
                val url = p.optString("licenceURL")
                val page =
                    p.optString("source").ifBlank {
                        "https://commons.wikimedia.org/wiki/File:" +
                            URLEncoder.encode(commons.replace(' ', '_'), "UTF-8")
                    }
                if (
                    p.optInt("bundled") == 0 ||
                        !names.matches(name) ||
                        author.isBlank() ||
                        licence.isBlank() ||
                        commons.isBlank() ||
                        !url.startsWith("https://") ||
                        !page.startsWith("https://")
                )
                    return@mapNotNull null
                val focus = p.optJSONArray("focus")
                fun point(n: Int) = focus?.optDouble(n, .5)?.toFloat()?.coerceIn(0f, 1f) ?: .5f
                Photo(
                    name,
                    author,
                    page,
                    licence,
                    url,
                    p.optString("season"),
                    point(0),
                    point(1),
                    section == "activities",
                )
            }
        }
    }

    fun own(row: Destination, date: LocalDate): Photo? {
        val list = places[row.id] ?: return null
        val season = if (date.monthValue in 5..11) "summer" else "winter"
        return list.find { it.season == season }
            ?: list.find { it.season.isBlank() }
            ?: list.firstOrNull()?.takeUnless { row.topic == Topic.Hikes || row.label == "Viewpoint" }
    }

    fun pick(row: Destination, date: LocalDate): Photo? {
        own(row, date)?.let {
            return it
        }
        val key =
            when (row.topic) {
                Topic.Trips -> return null // No other town's picture.
                Topic.Events -> "event"
                Topic.Hikes -> "hike"
                Topic.Ski -> "ski"
                Topic.Bike -> "mtb"
            }
        val choices = examples[key]?.takeIf { it.isNotEmpty() } ?: return null
        return choices[Math.floorMod(row.id.hashCode(), choices.size)]
    }
}
