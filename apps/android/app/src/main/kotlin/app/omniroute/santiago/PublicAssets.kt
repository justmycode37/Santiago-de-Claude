package app.omniroute.santiago

import java.io.FileNotFoundException
import java.io.IOException
import java.io.InputStream
import org.json.JSONArray
import org.json.JSONException

/**
 * The names directly under `assets/public`, as `tools/assets.mjs` recorded them. `AssetManager.list` searches the whole
 * APK while holding the lock that other asset reads and the main thread need, so start-up reads this first. Empty when
 * the table is absent or unreadable.
 */
internal fun publicNames(open: (String) -> InputStream): List<String> =
    try {
        val table = JSONArray(open("public-files.json").bufferedReader().use { it.readText() })
        List(table.length()) { table.getString(it) }
    } catch (_: IOException) {
        emptyList()
    } catch (_: JSONException) {
        emptyList()
    }

/**
 * Opens the file under `public/` that [pick] chooses, or null when the build has none. Only a hit in the table is
 * believed: a missing, unreadable or outdated table is checked against [list].
 */
internal fun openPublic(
    open: (String) -> InputStream,
    list: (String) -> Array<out String>?,
    pick: (List<String>) -> String?,
): InputStream? {
    pick(publicNames(open))?.let { name ->
        try {
            return open("public/$name")
        } catch (_: FileNotFoundException) {
            // Outdated table.
        }
    }
    val name = pick(list("public")?.asList().orEmpty()) ?: return null
    return open("public/$name")
}
