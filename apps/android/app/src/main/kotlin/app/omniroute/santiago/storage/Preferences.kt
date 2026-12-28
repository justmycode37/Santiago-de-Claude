package app.omniroute.santiago.storage

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.omniroute.santiago.community.CommunityEngine
import app.omniroute.santiago.community.CommunityLayers
import app.omniroute.santiago.community.EventFilters
import app.omniroute.santiago.community.communityGroupKeys
import app.omniroute.santiago.fares.FareHistoryStore
import app.omniroute.santiago.kante.coord
import kante.v1.Coord
import kante.v1.Hills
import kante.v1.Mode
import kante.v1.PlanOptions
import kante.v1.Stairs
import kotlin.math.abs
import kotlin.math.round
import org.json.JSONArray
import org.json.JSONObject

internal val transportModes =
    linkedMapOf(
        "train" to listOf(Mode.MODE_RAIL, Mode.MODE_RACK),
        "tram" to listOf(Mode.MODE_TRAM, Mode.MODE_METRO),
        "bus" to listOf(Mode.MODE_BUS, Mode.MODE_ON_DEMAND, Mode.MODE_OTHER),
        "ship" to listOf(Mode.MODE_BOAT),
        "cableway" to listOf(Mode.MODE_CABLEWAY, Mode.MODE_FUNICULAR, Mode.MODE_LIFT),
    )
internal val paces = listOf(3.0, 4.0, 4.7, 5.5, 6.5)
internal val addonNames =
    linkedMapOf(
        "station-3d" to "3D stations",
        "ar" to "AR camera",
        "events" to "Community events",
        "places" to "Places on the map",
        "fares" to "Fare optimizer",
        "hiking" to "Hiking",
        "ski" to "Ski areas",
        "mtb" to "Mountain biking",
    )

internal data class Preferences(
    val walkKmh: Double = 4.7,
    val stepFree: Boolean = false,
    val wheelchair: Boolean = false,
    val fewerStairs: Boolean = false,
    val noEscalators: Boolean = false,
    val autoSpeed: Boolean = false,
    val avoidHills: Boolean = false,
    val ignoreHills: Boolean = false,
    val flatterChanges: Boolean = true,
    val extraChangeMin: Int = 0,
    val maxWalkMin: Int = 20,
    val lessWalking: Boolean = false,
    val fewerChanges: Boolean = false,
    val lessOutside: Boolean = false,
    val modes: Set<String> = transportModes.keys,
    val liveVehicles: Boolean = false,
    val twoFingerTurn: Boolean = true,
    val alternativeSettings: Boolean = false,
    val stations3dMap: Boolean = true,
    val buildings3d: Boolean = true,
    val firstPerson: Boolean = false,
    val alightBuzz: Boolean = true,
    val tripNotice: Boolean = true,
    val searchHistory: Boolean = true,
    val fareTracking: Boolean = false,
    val newcomer: Boolean = false,
    val lowVision: Boolean = false,
    val freeFood: Boolean = false,
    val women: Boolean = false,
    val adaptiveSport: Boolean = false,
) {
    val needsStepFree
        get() = stepFree || wheelchair

    // Route priorities can change for one trip. Accessibility and limits always follow Settings.
    fun withPriorities(other: Preferences) =
        copy(
            lessWalking = other.lessWalking,
            fewerChanges = other.fewerChanges,
            lessOutside = other.lessOutside,
            avoidHills = other.avoidHills,
            ignoreHills = other.ignoreHills,
        )

    // Match apps/web/src/engine-journey.ts. A transfer with a lift, or at a slower
    // walking speed, needs at least a minute in hand in addition to the walk.
    fun options(): PlanOptions =
        PlanOptions.newBuilder()
            .apply {
                walkSpeed = (round(walkKmh / 3.6 * 1000) / 1000).toFloat()
                stairs =
                    when {
                        needsStepFree -> Stairs.STAIRS_NEVER
                        fewerStairs -> Stairs.STAIRS_AVOID
                        else -> Stairs.STAIRS_OK
                    }
                escalators = !(noEscalators || needsStepFree)
                wheelchair = this@Preferences.wheelchair
                hills =
                    when {
                        avoidHills -> Hills.HILLS_AVOID
                        ignoreHills -> Hills.HILLS_IGNORE
                        else -> Hills.HILLS_NORMAL
                    }
                flatterChanges = avoidHills || (this@Preferences.flatterChanges && !ignoreHills)
                transferMarginS = maxOf(extraChangeMin * 60, if (needsStepFree || walkKmh < 4.7) 60 else 0)
                maxWalkMin = this@Preferences.maxWalkMin.toFloat()
                if (this@Preferences.modes != transportModes.keys)
                    addAllModes(this@Preferences.modes.flatMap { transportModes[it].orEmpty() })
            }
            .build()

    fun encode(onTopOf: JSONObject = JSONObject()): JSONObject = onTopOf.apply {
        put("walkChanges", true)
        put("walkKmh", walkKmh).put("stepFree", stepFree).put("wheelchair", wheelchair)
        put("fewerStairs", fewerStairs).put("noEscalators", noEscalators).put("autoSpeed", autoSpeed)
        put("lessWalking", lessWalking).put("fewerChanges", fewerChanges)
        put("avoidHills", avoidHills).put("ignoreHills", ignoreHills).put("flatterChanges", flatterChanges)
        put("extraChangeMin", extraChangeMin).put("maxWalkMin", maxWalkMin).put("lessOutside", lessOutside)
        put("modes", if (modes == transportModes.keys) JSONObject.NULL else JSONArray(modes))
        put("liveVehicles", liveVehicles)
            .put("twoFingerTurn", twoFingerTurn)
            .put("alternativeSettings", alternativeSettings)
        put("stations3dMap", stations3dMap).put("buildings3d", buildings3d).put("firstPerson", firstPerson)
        put("alightBuzz", alightBuzz).put("tripNotice", tripNotice).put("searchHistory", searchHistory)
        put("fareTracking", fareTracking).put("newcomer", newcomer).put("lowVision", lowVision)
        put("freeFood", freeFood).put("women", women).put("adaptiveSport", adaptiveSport)
    }

    companion object {
        fun read(json: JSONObject): Preferences =
            with(json) {
                val speed = optDouble("walkKmh", 4.7).takeIf { it.isFinite() && it > 0 } ?: 4.7
                val changes = optInt("extraChangeMin").takeIf { it in 0..15 } ?: 0
                val selected = optJSONArray("modes")
                Preferences(
                    walkKmh = paces.minBy { abs(it - speed) },
                    stepFree = optBoolean("stepFree"),
                    wheelchair = optBoolean("wheelchair"),
                    fewerStairs = optBoolean("fewerStairs"),
                    noEscalators = optBoolean("noEscalators"),
                    autoSpeed = optBoolean("autoSpeed"),
                    avoidHills = optBoolean("avoidHills"),
                    ignoreHills = optBoolean("ignoreHills") && !optBoolean("avoidHills"),
                    flatterChanges = optBoolean("flatterChanges", true),
                    extraChangeMin = if (!optBoolean("walkChanges") && changes == 2) 0 else changes,
                    maxWalkMin = optInt("maxWalkMin").takeIf { it in 5..60 } ?: 20,
                    lessWalking = optBoolean("lessWalking"),
                    fewerChanges = optBoolean("fewerChanges"),
                    lessOutside = optBoolean("lessOutside"),
                    modes =
                        selected
                            ?.let { a ->
                                (0 until a.length()).map { a.optString(it) }.intersect(transportModes.keys)
                            }
                            .orEmpty()
                            .ifEmpty { transportModes.keys },
                    liveVehicles = optBoolean("liveVehicles"),
                    twoFingerTurn = optBoolean("twoFingerTurn", true),
                    alternativeSettings = optBoolean("alternativeSettings"),
                    stations3dMap = optBoolean("stations3dMap", true),
                    buildings3d = optBoolean("buildings3d", true),
                    firstPerson = optBoolean("firstPerson"),
                    alightBuzz = optBoolean("alightBuzz", true),
                    tripNotice = optBoolean("tripNotice", true),
                    searchHistory = optBoolean("searchHistory", true),
                    fareTracking = optBoolean("fareTracking"),
                    newcomer = optBoolean("newcomer"),
                    lowVision = optBoolean("lowVision"),
                    freeFood = optBoolean("freeFood"),
                    women = optBoolean("women"),
                    adaptiveSport = optBoolean("adaptiveSport"),
                )
            }
    }
}

internal class Settings(private val storage: WebStorage, context: Context? = null) {
    private val application = context?.applicationContext
    var prefs by mutableStateOf(Preferences())
        private set

    var language by mutableStateOf("en")
        private set

    var theme by mutableStateOf("system")
        private set

    var onboarded by mutableStateOf(false)
        private set

    var addons by mutableStateOf<Map<String, Boolean>>(emptyMap())
        private set

    var overlays by mutableStateOf(false)
        private set

    private var communityApplied = false
    private val liquidGlassState = mutableStateOf(false)
    val liquidGlass: Boolean
        get() = liquidGlassState.value

    private val savedGlassAppearance = mutableStateOf(GlassAppearance())
    private val previewedGlassAppearance = mutableStateOf<GlassAppearance?>(null)
    /** The tuning to draw with: the preview while one is running, else the saved one. */
    val glassAppearance: GlassAppearance
        get() = previewedGlassAppearance.value ?: savedGlassAppearance.value

    val lastArriveBy
        get() = storage["timeMode"] == "arr"

    fun load() {
        prefs = Preferences.read(storage.json("app-settings"))
        // Before central settings, the web app stored its event tags as an array.
        if (storage["app-settings"] == null)
            storage["event-preferences"]?.let { raw ->
                val tags = runCatching { JSONArray(raw) }.getOrNull() ?: return@let
                val old = (0 until tags.length()).mapTo(mutableSetOf()) { tags.optString(it) }
                prefs =
                    prefs.copy(
                        newcomer = "newcomers" in old || "language" in old,
                        lowVision = "blind-low-vision" in old,
                        freeFood = "free-food" in old,
                        women = "women" in old,
                        adaptiveSport = "adaptive-sport" in old,
                    )
            }
        overlays = storage["eventsOn"] == "1"
        liquidGlassState.value = storage.nativeFlag(NATIVE_LIQUID_GLASS_KEY, default = false)
        savedGlassAppearance.value = GlassAppearance.decode(storage.nativeValue(NATIVE_GLASS_APPEARANCE_KEY))
        previewedGlassAppearance.value = null
        language = storage["app-language"]?.takeIf { it.length in 2..16 } ?: "en"
        theme = storage["theme"]?.takeIf { it == "light" || it == "dark" } ?: "system"
        onboarded =
            when (storage["onboarding"]) {
                "started" -> false
                "done" -> true
                else ->
                    listOf("app-settings", "app-language", "theme", "lastLocation", "event-preferences").any {
                        storage[it] != null
                    }
            }
        val switches = storage.json("app-extensions").optJSONObject("on")
        addons =
            when {
                switches != null -> switches.keys().asSequence().associateWith { switches.optBoolean(it) }
                onboarded -> addonNames.keys.associateWith { true }
                else -> emptyMap()
            }
    }

    fun toggleOverlays(show: Boolean) {
        overlays = show
        storage["eventsOn"] = if (show) "1" else null
        if (show) application?.let(::ensureCommunityApplied)
    }

    fun rememberTimeMode(arriveBy: Boolean) {
        storage["timeMode"] = if (arriveBy) "arr" else null
    }

    /** Applies community settings once if startup deferred them while overlays were off. */
    fun ensureCommunityApplied(context: Context) {
        if (!communityApplied) applyCommunitySettings(context)
    }

    /**
     * The native layer picker and Classic expose the same switches. Keep native-only event kinds when importing
     * Classic's five broad filters.
     */
    fun applyCommunitySettings(context: Context) {
        val engine = CommunityEngine.of(context).settings
        val hidden = storage.json("app-settings").optJSONArray("mapHidden")
        val layers =
            if (hidden == null) CommunityLayers.FIRST
            else {
                val keys = (0 until hidden.length()).mapTo(mutableSetOf()) { hidden.optString(it) }
                CommunityLayers(communityGroupKeys().toSet() - keys)
            }
        if (!engine.hasLoadedOrSetLayers || layers != engine.layersFlow.value) engine.setLayers(layers)
        syncCommunityFilters(context)
        communityApplied = true
    }

    private fun syncCommunityFilters(context: Context) {
        CommunityEngine.of(context)
            .settings
            .setBroadFilters(
                newcomer = prefs.newcomer,
                lowVision = prefs.lowVision,
                freeFood = prefs.freeFood,
                women = prefs.women,
                adaptiveSport = prefs.adaptiveSport,
            )
    }

    fun updateCommunityLayers(context: Context, transform: (CommunityLayers) -> CommunityLayers): CommunityLayers {
        ensureCommunityApplied(context)
        val updated = CommunityEngine.of(context).settings.updateLayers(transform)
        captureCommunitySettings(context)
        return updated
    }

    fun toggleCommunityLayer(context: Context, key: String): CommunityLayers =
        updateCommunityLayers(context) { it.with(key, key !in it.on) }

    fun captureCommunitySettings(context: Context) {
        ensureCommunityApplied(context)
        val engine = CommunityEngine.of(context).settings
        val updated =
            if (engine.hasLoadedOrSetFilters) {
                val filters = engine.filtersFlow.value
                prefs.copy(
                    newcomer = filters.newcomer,
                    lowVision = filters.lowVision,
                    freeFood = filters.freeFood,
                    women = filters.women,
                    adaptiveSport = filters.adaptiveSport,
                )
            } else prefs
        val layers = if (engine.hasLoadedOrSetLayers) engine.layersFlow.value else engine.layers()
        val old = storage.json("app-settings")
        val hidden = communityGroupKeys() - layers.on
        val prior = old.optJSONArray("mapHidden")
        val defaults = communityGroupKeys() - CommunityLayers.FIRST.on
        if (
            updated == prefs &&
                (if (prior == null) defaults == hidden else prior.toString() == JSONArray(hidden).toString())
        )
            return
        prefs = updated
        storage["app-settings"] = updated.encode(old).put("mapHidden", JSONArray(hidden)).toString()
    }

    fun update(next: Preferences) {
        val before = prefs
        prefs = next
        storage["app-settings"] = next.encode(storage.json("app-settings")).toString()
        if (
            before.newcomer != next.newcomer ||
                before.lowVision != next.lowVision ||
                before.women != next.women ||
                before.freeFood != next.freeFood ||
                before.adaptiveSport != next.adaptiveSport
        ) {
            application?.let(::syncCommunityFilters)
        }
    }

    fun chooseLanguage(next: String) {
        language = next
        storage["app-language"] = next
    }

    fun chooseTheme(next: String) {
        theme = next
        storage["theme"] = next.takeUnless { it == "system" }
    }

    fun setLiquidGlass(enabled: Boolean) {
        if (liquidGlassState.value == enabled) return
        liquidGlassState.value = enabled
        storage.setNativeFlag(NATIVE_LIQUID_GLASS_KEY, enabled.takeIf { it })
    }

    /** Shows [value] at once without writing to disk, for a slider being dragged; null drops the preview. */
    fun previewGlassAppearance(value: GlassAppearance?) {
        previewedGlassAppearance.value = value?.sanitized()
    }

    /** Saves [value] and ends any preview. The default tuning is stored as no key at all. */
    fun setGlassAppearance(value: GlassAppearance) {
        val next = value.sanitized()
        savedGlassAppearance.value = next
        previewedGlassAppearance.value = null
        storage.setNativeValue(NATIVE_GLASS_APPEARANCE_KEY, next.takeUnless { it == GlassAppearance() }?.encode())
    }

    /** Default tuning again; the opt-in stays as it is. */
    fun resetGlassAppearance() {
        setGlassAppearance(GlassAppearance())
    }

    fun addon(id: String, value: Boolean?) {
        require(id in addonNames)
        addons = if (value == null) addons - id else addons + (id to value)
        saveAddons()
    }

    fun completeIntro() {
        onboarded = true
        storage["onboarding"] = "done"
        saveAddons()
    }

    fun reset() {
        prefs = Preferences()
        storage["app-settings"] = prefs.encode(JSONObject()).toString()
        rememberTimeMode(false)
        chooseTheme("system")
        setLiquidGlass(false)
        resetGlassAppearance()
        application?.let { app ->
            val fare = FareHistoryStore.from(app)
            if (fare.profile().hasHalfFare == true) fare.setHalfFare(false)
            CommunityEngine.of(app).settings.setFilters(EventFilters())
            applyCommunitySettings(app)
        }
    }

    private fun saveAddons() {
        storage["app-extensions"] = JSONObject().put("v", 1).put("on", JSONObject(addons)).toString()
    }

    fun startPoint(): Coord? = runCatching {
        val loc = JSONArray(storage["lastLocation"] ?: return null)
        val lon = loc.getDouble(0)
        val lat = loc.getDouble(1)
        if (lon in 5.7..10.7 && lat in 45.6..48.0) coord(lat, lon) else null
    }
        .getOrNull()

    fun rememberLocation(latitude: Double, longitude: Double) {
        if (longitude !in 5.7..10.7 || latitude !in 45.6..48.0) return
        storage["lastLocation"] =
            JSONArray().put(round(longitude * 10000) / 10000).put(round(latitude * 10000) / 10000).toString()
    }
}
