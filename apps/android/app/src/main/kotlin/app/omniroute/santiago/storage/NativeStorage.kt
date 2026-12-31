package app.omniroute.santiago.storage

import android.content.Context
import org.json.JSONObject

private val storageKeys =
    setOf(
        "saved-places-v1",
        "saved-journeys-v1",
        "search-history-v1",
        "app-settings",
        "app-language",
        "theme",
        "onboarding",
        "app-extensions",
        "lastLocation",
        "mapView",
        "timeMode",
        "eventsOn",
    )

/** Settings and the saved library. Fares, hikes and sports have their own stores. */
internal class NativeStorage(context: Context) {
    val cards = SavedCards(context.applicationContext)
    private val prefs = context.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE)

    /** A type mismatch must stop a read-modify-write instead of starting a new file. */
    fun readString(key: String): String? = prefs.getString(key, null)

    operator fun get(key: String): String? =
        try {
            readString(key)
        } catch (_: ClassCastException) {
            null
        }

    operator fun set(key: String, value: String?) {
        require(key in storageKeys)
        if (value != null && get(key) == value) return
        prefs.edit().putString(key, value).apply()
    }

    fun json(key: String) = get(key)?.let { runCatching { JSONObject(it) }.getOrNull() } ?: JSONObject()
}
