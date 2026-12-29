package app.omniroute.santiago.data

import android.content.Context
import android.content.SharedPreferences
import app.omniroute.santiago.api.KanteRequests
import app.omniroute.santiago.api.SharedPlace
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

@Serializable
enum class AppLanguage(val code: String, val label: String) {
    AUTO("auto", "Automatic"),
    EN("en", "English"),
    DE("de", "Deutsch"),
    FR("fr", "Français"),
    IT("it", "Italiano"),
}

@Serializable
enum class ThemePreference(val label: String) {
    SYSTEM("System"),
    LIGHT("Light"),
    DARK("Dark"),
}

@Serializable
enum class WalkSpeed(val factor: Float, val label: String) {
    SLOW(0.9f, "Slow"),
    NORMAL(1.3f, "Normal"),
    FAST(1.6f, "Fast"),
}

@Serializable
enum class SavedPlaceRole {
    HOME,
    WORK,
    FAVORITE,
}

@Serializable
data class StoredPlace(
    val id: String = "",
    val name: String,
    val detail: String = "",
    val lat: Double? = null,
    val lon: Double? = null,
    val isStation: Boolean = true,
) {
    fun toProtoPlace(): Place {
        val builder =
            Place.newBuilder()
                .setId(id)
                .setName(name)
                .setKind(if (isStation) PlaceKind.PLACE_KIND_STATION else PlaceKind.PLACE_KIND_ADDRESS)
        if (detail.isNotBlank()) {
            builder.setDetail(detail)
        }
        if (lat != null && lon != null) {
            builder.setPos(KanteRequests.coord(lat, lon))
        }
        return builder.build()
    }

    fun toSharedPlace(): SharedPlace =
        SharedPlace(id = id.takeIf { it.isNotBlank() }, name = name, lat = lat, lon = lon)

    companion object {
        fun fromProtoPlace(place: Place): StoredPlace =
            StoredPlace(
                id = place.id,
                name = place.name,
                detail = if (place.hasDetail()) place.detail else "",
                lat = if (place.hasPos()) place.pos.latE7 / 1e7 else null,
                lon = if (place.hasPos()) place.pos.lonE7 / 1e7 else null,
                isStation = place.kind == PlaceKind.PLACE_KIND_STATION,
            )

        fun fromSharedPlace(shared: SharedPlace): StoredPlace =
            StoredPlace(
                id = shared.id.orEmpty(),
                name = shared.name,
                lat = shared.lat,
                lon = shared.lon,
                isStation = !shared.id.isNullOrBlank(),
            )
    }
}

@Serializable
data class SavedPlace(
    val id: String,
    val label: String,
    val role: SavedPlaceRole = SavedPlaceRole.FAVORITE,
    val place: StoredPlace,
    val createdAtMs: Long = 0L,
)

@Serializable
data class SavedJourney(
    val id: String,
    val from: StoredPlace,
    val to: StoredPlace,
    val via: List<StoredPlace> = emptyList(),
    val depEpochSec: Long,
    val arrEpochSec: Long,
    val durationSec: Int,
    val transfers: Int,
    val lines: List<String> = emptyList(),
    val shareToken: String = "",
    val savedAtMs: Long = 0L,
)

@Serializable
data class UserSettings(
    val language: AppLanguage = AppLanguage.AUTO,
    val theme: ThemePreference = ThemePreference.SYSTEM,
    val walkSpeed: WalkSpeed = WalkSpeed.NORMAL,
    val stepFree: Boolean = false,
    val excludedModes: Set<String> = emptySet(),
    val showLiveVehicles: Boolean = true,
) {
    /** Returns the explicit Kante [Mode] allow-list when any mode filter is disabled, or empty for all. */
    fun allowedModes(): Set<Mode> {
        if (excludedModes.isEmpty()) return emptySet()
        return FILTERABLE_MODES.filterNot { it.name in excludedModes }.toSet()
    }

    companion object {
        val FILTERABLE_MODES: List<Mode> =
            listOf(
                Mode.MODE_RAIL,
                Mode.MODE_TRAM,
                Mode.MODE_BUS,
                Mode.MODE_METRO,
                Mode.MODE_BOAT,
                Mode.MODE_FUNICULAR,
                Mode.MODE_CABLEWAY,
            )
    }
}

/**
 * Local `SharedPreferences` persistence for settings, saved places, saved journeys, and search history.
 *
 * Corrupt JSON entries fall back cleanly to safe empty/default values so the app never crashes on upgrade.
 */
class AppStorage(
    private val prefs: SharedPreferences,
) {
    constructor(context: Context) : this(context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE))

    private val json = Json {
        encodeDefaults = true
        ignoreUnknownKeys = true
    }

    fun loadSettings(): UserSettings {
        val raw = prefs.getString(KEY_SETTINGS, null) ?: return UserSettings()
        return decodeOrDefault(raw) { UserSettings() }
    }

    fun saveSettings(settings: UserSettings) {
        prefs.edit().putString(KEY_SETTINGS, json.encodeToString(settings)).apply()
    }

    fun loadSavedPlaces(): List<SavedPlace> {
        val raw = prefs.getString(KEY_SAVED_PLACES, null) ?: return emptyList()
        return decodeOrDefault(raw) { emptyList() }
    }

    fun upsertSavedPlace(savedPlace: SavedPlace): List<SavedPlace> {
        val current = loadSavedPlaces().toMutableList()
        when (savedPlace.role) {
            SavedPlaceRole.HOME,
            SavedPlaceRole.WORK -> {
                current.removeAll { it.role == savedPlace.role || it.id == savedPlace.id }
                current.add(0, savedPlace)
            }
            SavedPlaceRole.FAVORITE -> {
                current.removeAll {
                    it.id == savedPlace.id ||
                        (it.role == SavedPlaceRole.FAVORITE && samePlace(it.place, savedPlace.place))
                }
                current.add(savedPlace)
            }
        }
        val trimmed = current.take(MAX_SAVED_PLACES)
        prefs.edit().putString(KEY_SAVED_PLACES, json.encodeToString(trimmed)).apply()
        return trimmed
    }

    fun removeSavedPlace(id: String): List<SavedPlace> {
        val updated = loadSavedPlaces().filterNot { it.id == id }
        prefs.edit().putString(KEY_SAVED_PLACES, json.encodeToString(updated)).apply()
        return updated
    }

    fun findSavedPlaceByRole(role: SavedPlaceRole): SavedPlace? = loadSavedPlaces().firstOrNull { it.role == role }

    fun loadSavedJourneys(): List<SavedJourney> {
        val raw = prefs.getString(KEY_SAVED_JOURNEYS, null) ?: return emptyList()
        return decodeOrDefault(raw) { emptyList() }
    }

    fun saveJourney(journey: SavedJourney): List<SavedJourney> {
        val current = loadSavedJourneys().toMutableList()
        current.removeAll {
            it.id == journey.id || (journey.shareToken.isNotBlank() && it.shareToken == journey.shareToken)
        }
        current.add(0, journey)
        val trimmed = current.take(MAX_SAVED_JOURNEYS)
        prefs.edit().putString(KEY_SAVED_JOURNEYS, json.encodeToString(trimmed)).apply()
        return trimmed
    }

    fun removeSavedJourney(id: String): List<SavedJourney> {
        val updated = loadSavedJourneys().filterNot { it.id == id }
        prefs.edit().putString(KEY_SAVED_JOURNEYS, json.encodeToString(updated)).apply()
        return updated
    }

    fun loadSearchHistory(): List<StoredPlace> {
        val raw = prefs.getString(KEY_HISTORY, null) ?: return emptyList()
        return decodeOrDefault(raw) { emptyList() }
    }

    fun recordSearchHistory(place: StoredPlace): List<StoredPlace> {
        if (place.name.isBlank()) return loadSearchHistory()
        val current = loadSearchHistory().toMutableList()
        current.removeAll { samePlace(it, place) }
        current.add(0, place)
        val trimmed = current.take(MAX_HISTORY)
        prefs.edit().putString(KEY_HISTORY, json.encodeToString(trimmed)).apply()
        return trimmed
    }

    fun clearSearchHistory() {
        prefs.edit().remove(KEY_HISTORY).apply()
    }

    fun resetAll() {
        prefs.edit().clear().apply()
    }

    private fun samePlace(a: StoredPlace, b: StoredPlace): Boolean =
        when {
            a.id.isNotBlank() && b.id.isNotBlank() -> a.id == b.id
            else -> a.name.equals(b.name, ignoreCase = true)
        }

    private inline fun <reified T> decodeOrDefault(raw: String, fallback: () -> T): T =
        try {
            json.decodeFromString<T>(raw)
        } catch (_: Exception) {
            fallback()
        }

    companion object {
        const val PREFS_NAME = "santiago.prefs"
        private const val KEY_SETTINGS = "settings_v1"
        private const val KEY_SAVED_PLACES = "saved_places_v1"
        private const val KEY_SAVED_JOURNEYS = "saved_journeys_v1"
        private const val KEY_HISTORY = "search_history_v1"
        private const val MAX_SAVED_PLACES = 40
        private const val MAX_SAVED_JOURNEYS = 30
        private const val MAX_HISTORY = 20
    }
}
