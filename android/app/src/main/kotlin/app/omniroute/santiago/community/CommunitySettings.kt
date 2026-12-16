package app.omniroute.santiago.community

import android.content.Context

/** A place to keep a few strings: the app's own SharedPreferences, or a map in the tests. */
internal interface KeyValues {
    fun get(key: String): String?
    fun put(key: String, value: String)
}

internal class PrefsValues(context: Context) : KeyValues {
    private val prefs = context.applicationContext.getSharedPreferences(FILE, Context.MODE_PRIVATE)
    override fun get(key: String): String? = prefs.getString(key, null)
    override fun put(key: String, value: String) { prefs.edit().putString(key, value).apply() }

    companion object {
        /** Its own file: nothing of the app's other preferences is read or changed. */
        const val FILE = "community_layers"
    }
}

/**
 * Which groups of the map are switched on (Settings › Events and places: "events", "toilets", "water"… the keys of
 * map-layers.ts GROUPS). Only events, toilets and drinking water are on at first, as on the web.
 */
data class CommunityLayers(val on: Set<String>) {
    /** Community events show on the map. */
    val events: Boolean get() = EVENTS_GROUP in on

    /** Any group of places shows on the map. */
    val places: Boolean get() = on.any { it != EVENTS_GROUP }

    /** The groups of places that show. */
    val placeGroups: Set<String> get() = on - EVENTS_GROUP

    fun with(key: String, enabled: Boolean) = CommunityLayers(if (enabled) on + key else on - key)

    companion object {
        val FIRST = CommunityLayers(setOf(EVENTS_GROUP, "toilets", "water"))
    }
}

/** What is saved on the device: the map groups and the event filters. Never sent anywhere. */
internal class CommunitySettings(private val store: KeyValues) {
    fun layers(): CommunityLayers {
        val saved = store.get(LAYERS) ?: return CommunityLayers.FIRST
        val known = PlaceCatalog.groups.map { it.key }.toSet()
        return CommunityLayers(saved.split(',').filter { it in known }.toSet())
    }

    fun setLayers(layers: CommunityLayers) = store.put(LAYERS, layers.on.sorted().joinToString(","))

    fun filters(): EventFilters {
        val saved = store.get(FILTERS)?.split(',')?.toSet().orEmpty()
        val kinds = store.get(KINDS)?.split(',')?.filter { EventKind.of(it) != null }?.toSet().orEmpty()
        return EventFilters(
            newcomer = "newcomer" in saved, lowVision = "lowVision" in saved, freeFood = "freeFood" in saved,
            women = "women" in saved, adaptiveSport = "adaptiveSport" in saved,
            kinds = kinds, languageCourses = "languageCourses" in saved,
        )
    }

    fun setFilters(filters: EventFilters) {
        val on = buildList {
            if (filters.newcomer) add("newcomer")
            if (filters.lowVision) add("lowVision")
            if (filters.freeFood) add("freeFood")
            if (filters.women) add("women")
            if (filters.adaptiveSport) add("adaptiveSport")
            if (filters.languageCourses) add("languageCourses")
        }
        store.put(FILTERS, on.joinToString(","))
        store.put(KINDS, filters.kinds.sorted().joinToString(","))
    }

    private companion object {
        const val LAYERS = "layers"
        const val FILTERS = "event_filters"
        const val KINDS = "event_kinds"
    }
}
