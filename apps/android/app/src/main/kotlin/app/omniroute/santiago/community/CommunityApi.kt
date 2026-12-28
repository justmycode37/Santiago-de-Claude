package app.omniroute.santiago.community

import android.content.Context
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalContext
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Place
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.withContext

/**
 * The offline data behind the community screens: the events (public/…/community/events.json, made by
 * apps/android/tools/community.mjs), the place tiles (public/map-places/) and the saved switches. One per app; its
 * files are read on a background thread the first time they are asked for.
 */
internal class CommunityEngine(
    private val assets: AssetSource,
    val settings: CommunitySettings,
    private val clock: () -> Long = System::currentTimeMillis,
) {
    val places = PlaceStore(assets)

    @Volatile private var loaded: List<CommunityEvent>? = null

    /** Every event, past ones included; empty when the file is missing (the bundle step was not run). */
    @Synchronized
    fun allEvents(): List<CommunityEvent> =
        loaded ?: runCatching { parseEvents(assets.text(EVENTS_FILE)) }.getOrDefault(emptyList()).also { loaded = it }

    fun now(): Long = clock()

    /**
     * The events if they were read already; never reads the file and never waits (a screen's first frame may call it).
     */
    fun cachedEvents(): List<CommunityEvent>? = loaded

    /** Releases reloadable offline place tiles and (under background pressure) parsed events. */
    @Synchronized
    fun trimMemory(deep: Boolean) {
        places.trimCache(if (deep) 0 else 4)
        if (deep) loaded = null
    }

    fun visibleEvents(filters: EventFilters = settings.filters()): List<CommunityEvent> =
        EventRules.visible(allEvents(), filters, clock())

    fun event(id: String): CommunityEvent? = allEvents().firstOrNull { it.id == id }

    /** The pins for the map: the events for you and/or the places of the groups switched on. */
    fun pins(
        centerLat: Double,
        centerLon: Double,
        view: GeoBox?,
        events: Boolean,
        places: Boolean,
        words: Map<String, String> = emptyMap(),
    ): List<Place> {
        val out = ArrayList<Place>()
        if (events) out += Pins.events(visibleEvents(), centerLat, centerLon, view, words = words)
        if (places) out += Pins.places(this.places, settings.layers().placeGroups, centerLat, centerLon, view)
        return out
    }

    fun search(query: String, centerLat: Double, centerLon: Double, limit: Int): List<Place> {
        if (query.isBlank()) return emptyList()
        // an event still on, found by its words (the filters of "Events for you" do not hide what you search for)
        val events =
            EventRules.search(allEvents().filter { EventRules.matches(it, emptyList(), clock()) }, query)
                .sortedBy { metersBetween(centerLat, centerLon, it.lat, it.lon) }
                .take(limit)
                .map {
                    eventPlace(it)
                        .toBuilder()
                        .setDistM(metersBetween(centerLat, centerLon, it.lat, it.lon).toInt())
                        .build()
                }
        val found = Pins.searchPlaces(places, query, centerLat, centerLon, limit)
        return (events.take((limit + 1) / 2) + found).distinctBy { it.id }.take(limit)
    }

    companion object {
        const val EVENTS_FILE = "community/events.json"

        private class SharedEngine(val app: Context, val engine: CommunityEngine)

        @Volatile private var shared: SharedEngine? = null

        fun of(context: Context): CommunityEngine {
            val app = context.applicationContext // (the engine outlives any one screen)
            shared
                ?.takeIf { it.app === app }
                ?.let {
                    return it.engine
                }
            return synchronized(this) {
                shared?.takeIf { it.app === app }?.engine
                    ?: CommunityEngine(
                            AssetSource { path -> app.assets.open(path) },
                            CommunitySettings(PrefsValues(app)).also { it.prewarm() },
                        )
                        .also { shared = SharedEngine(app, it) }
            }
        }

        /** Trims cached tiles/events only if the engine was already instantiated. */
        fun trimMemory(deep: Boolean) {
            shared?.engine?.trimMemory(deep)
        }
    }
}

/**
 * The pins for the native map while the community sheet is closed: the community events for you (the filters saved by
 * the sheet) when [events] is on, the places of the groups switched on in the sheet when [places] is on. Read from the
 * app's own files, never from the network. [bounds] is what the map shows now; null = a few hundred metres around
 * [center]. Places are left out while the view is wider than about zoom 12.5 (as on the web map); events then show the
 * most important venues in view, or the nearest few when none is.
 *
 * Pin ids start with [COMMUNITY_EVENT_PREFIX] ("ev:") or [COMMUNITY_PLACE_PREFIX] ("pl:").
 */
suspend fun communityPins(
    context: Context,
    center: Coord,
    bounds: BBox?,
    events: Boolean,
    places: Boolean,
    words: Map<String, String> = emptyMap(),
): List<Place> =
    withContext(Dispatchers.Default) {
        if (!events && !places) return@withContext emptyList()
        CommunityEngine.of(context).pins(center.lat, center.lon, bounds?.asBox(), events, places, words)
    }

/**
 * Offline search of the community events (words of title, town, venue, kind and text; "deutschkurs" finds the language
 * courses) and of places near [center] ("wc", "apotheke", "drinking water"), as pins. Nothing leaves the device.
 */
suspend fun searchCommunity(context: Context, query: String, center: Coord, limit: Int = 12): List<Place> =
    withContext(Dispatchers.Default) {
        CommunityEngine.of(context).search(query, center.lat, center.lon, limit.coerceIn(1, 40))
    }

/** The map groups switched on, saved on the device (its own preferences file, "community_layers"). */
fun communityLayers(context: Context): CommunityLayers = CommunityEngine.of(context).settings.layers()

/** Single observable state flow of enabled community map groups for the application. */
fun communityLayersFlow(context: Context): StateFlow<CommunityLayers> =
    CommunityEngine.of(context).settings.also { it.prewarm() }.layersFlow

/**
 * Inexpensive single observable source of community map groups for Compose surfaces (`CommunitySheet`,
 * `MapTopicsPopover`, `AddonsScreen`, `MapWorkspace`). Reads in-memory state immediately with no repeated preference
 * parsing or disk waits in composition.
 */
@Composable
fun rememberCommunityLayers(context: Context = LocalContext.current): CommunityLayers {
    val app = context.applicationContext
    val settings = remember(app) { CommunityEngine.of(app).settings.also { it.prewarm() } }
    val layers by settings.layersFlow.collectAsState(Dispatchers.Main.immediate)
    return layers
}

/** Replaces the enabled community map groups immediately in memory and persists in order. */
fun setCommunityLayers(context: Context, layers: CommunityLayers) {
    CommunityEngine.of(context).settings.setLayers(layers)
}

/** Switches a map group on or off ("events", "toilets", "water", "health"… see [communityGroupKeys]). */
fun setCommunityLayer(context: Context, key: String, on: Boolean) {
    CommunityEngine.of(context).settings.updateLayers { it.with(key, on) }
}

/** The keys of the groups the sheet can switch, "events" first. */
fun communityGroupKeys(): List<String> = PlaceCatalog.groups.map { it.key }

/** The saved "Events for you" and kind filters. */
fun communityEventFilters(context: Context): EventFilters = CommunityEngine.of(context).settings.filters()

fun setCommunityEventFilters(context: Context, filters: EventFilters) =
    CommunityEngine.of(context).settings.setFilters(filters)

/** How a community pin is drawn: the circle's colour and the glyph on it (ARGB, SVG path data on a 24×24 grid). */
data class CommunityPinStyle(val fill: Long, val ink: Long, val glyph: String, val label: String)

/** The colour and glyph of a pin made by this package; null for any other place. */
fun communityPinStyle(place: Place): CommunityPinStyle? {
    if (place.id.startsWith(COMMUNITY_EVENT_PREFIX)) {
        val kind = EventKind.of(place.icon) ?: return null
        return CommunityPinStyle(kind.fill, kind.ink, kind.glyph, kind.label)
    }
    val ref = parsePlaceId(place.id) ?: return null
    val group = PlaceCatalog.groups.firstOrNull { it.key == ref.group } ?: return null
    val (fill, ink) = PlaceCatalog.colors[group.color] ?: return null
    return CommunityPinStyle(
        fill,
        ink,
        PlaceCatalog.glyphs[place.icon] ?: PlaceCatalog.glyphs.getValue(group.glyph),
        place.category.ifEmpty { group.label },
    )
}

/** Is this one of the pins [communityPins] makes? */
fun isCommunityPin(place: Place): Boolean =
    place.id.startsWith(COMMUNITY_EVENT_PREFIX) || place.id.startsWith(COMMUNITY_PLACE_PREFIX)
