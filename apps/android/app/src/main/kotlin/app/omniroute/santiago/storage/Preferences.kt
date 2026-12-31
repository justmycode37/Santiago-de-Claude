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
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.StartupPolicy
import app.omniroute.santiago.kante.coord
import kante.v1.Coord
import kante.v1.PlanOptions
import kotlin.math.round
import org.json.JSONArray
import org.json.JSONObject

internal val transportModes = StartupPolicy.modes.toSet()
internal val paces = StartupPolicy.paces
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

private fun resolve(saved: JSONObject?, reset: String? = null, layers: List<String>? = null): JSONObject {
    val request = JSONObject().put("saved", saved ?: JSONObject.NULL).put("reset", reset)
    if (layers != null) request.put("layers", JSONArray(layers))
    return checkNotNull(Rules.ask(RuleName.PREFERENCES, request) as? JSONObject) {
        "Preferences require the local Rust client"
    }
}

// Absence means first use. Pass an unreadable record to Rust as null so it cannot grant consent.
private fun NativeStorage.savedSettings(): JSONObject? = runCatching {
    readString("app-settings")?.let { JSONObject(it) } ?: JSONObject()
}
    .getOrNull()

internal fun NativeStorage.keepsSearches() = resolve(savedSettings()).getJSONObject("saved").getBoolean("searchHistory")

internal data class Preferences(
    val walkKmh: Double = StartupPolicy.Defaults.walkKmh,
    val stepFree: Boolean = StartupPolicy.Defaults.stepFree,
    val wheelchair: Boolean = StartupPolicy.Defaults.wheelchair,
    val fewerStairs: Boolean = StartupPolicy.Defaults.fewerStairs,
    val noEscalators: Boolean = StartupPolicy.Defaults.noEscalators,
    val autoSpeed: Boolean = StartupPolicy.Defaults.autoSpeed,
    val avoidHills: Boolean = StartupPolicy.Defaults.avoidHills,
    val ignoreHills: Boolean = StartupPolicy.Defaults.ignoreHills,
    val flatterChanges: Boolean = StartupPolicy.Defaults.flatterChanges,
    val extraChangeMin: Int = StartupPolicy.Defaults.extraChangeMin,
    val maxWalkMin: Int = StartupPolicy.Defaults.maxWalkMin,
    val lessWalking: Boolean = StartupPolicy.Defaults.lessWalking,
    val fewerChanges: Boolean = StartupPolicy.Defaults.fewerChanges,
    val lessOutside: Boolean = StartupPolicy.Defaults.lessOutside,
    val modes: Set<String> = transportModes,
    val liveVehicles: Boolean = StartupPolicy.Defaults.liveVehicles,
    val twoFingerTurn: Boolean = StartupPolicy.Defaults.twoFingerTurn,
    val alternativeSettings: Boolean = StartupPolicy.Defaults.alternativeSettings,
    val stations3dMap: Boolean = StartupPolicy.Defaults.stations3dMap,
    val buildings3d: Boolean = StartupPolicy.Defaults.buildings3d,
    val firstPerson: Boolean = StartupPolicy.Defaults.firstPerson,
    val alightBuzz: Boolean = StartupPolicy.Defaults.alightBuzz,
    val tripNotice: Boolean = StartupPolicy.Defaults.tripNotice,
    val searchHistory: Boolean = StartupPolicy.Defaults.searchHistory,
    val fareTracking: Boolean = StartupPolicy.Defaults.fareTracking,
    val newcomer: Boolean = StartupPolicy.Defaults.newcomer,
    val lowVision: Boolean = StartupPolicy.Defaults.lowVision,
    val freeFood: Boolean = StartupPolicy.Defaults.freeFood,
    val women: Boolean = StartupPolicy.Defaults.women,
    val adaptiveSport: Boolean = StartupPolicy.Defaults.adaptiveSport,
) {
    // The settings value is immutable. Repeated Compose reads and request construction share one Rust answer.
    @Volatile private var answer: JSONObject? = null
    private val resolved: JSONObject
        get() = answer ?: resolve(encode()).also { answer = it }

    val needsStepFree
        get() = resolved.getJSONObject("effective").getBoolean("stepFree")

    val paceIndex
        get() = resolved.getInt("paceIndex")

    fun resettingTravel(): Preferences = fromAnswer(resolve(encode(), reset = "travel"))

    // Route priorities can change for one trip. Accessibility and limits always follow Settings.
    fun withPriorities(other: Preferences) =
        copy(
            lessWalking = other.lessWalking,
            fewerChanges = other.fewerChanges,
            lessOutside = other.lessOutside,
            avoidHills = other.avoidHills,
            ignoreHills = other.ignoreHills,
        )

    fun options(): PlanOptions {
        val plan = resolved.getJSONObject("options")
        return PlanOptions.newBuilder()
            .apply {
                walkSpeed = plan.getDouble("walkSpeed").toFloat()
                stairsValue = plan.getInt("stairs")
                escalators = plan.getBoolean("escalators")
                wheelchair = plan.getBoolean("wheelchair")
                hillsValue = plan.getInt("hills")
                flatterChanges = plan.getBoolean("flatterChanges")
                transferMarginS = plan.getInt("transferMarginS")
                maxWalkMin = plan.getInt("maxWalkMin").toFloat()
                plan.optJSONArray("modes")?.let { modes ->
                    for (i in 0 until modes.length()) addModesValue(modes.getInt(i))
                }
            }
            .build()
    }

    fun encode(onTopOf: JSONObject = JSONObject()): JSONObject = onTopOf.apply {
        put("walkKmh", walkKmh).put("stepFree", stepFree).put("wheelchair", wheelchair)
        put("fewerStairs", fewerStairs).put("noEscalators", noEscalators).put("autoSpeed", autoSpeed)
        put("lessWalking", lessWalking).put("fewerChanges", fewerChanges)
        put("avoidHills", avoidHills).put("ignoreHills", ignoreHills).put("flatterChanges", flatterChanges)
        put("extraChangeMin", extraChangeMin).put("maxWalkMin", maxWalkMin).put("lessOutside", lessOutside)
        put("modes", if (modes == transportModes) JSONObject.NULL else JSONArray(modes))
        put("liveVehicles", liveVehicles)
            .put("twoFingerTurn", twoFingerTurn)
            .put("alternativeSettings", alternativeSettings)
        put("stations3dMap", stations3dMap).put("buildings3d", buildings3d).put("firstPerson", firstPerson)
        put("alightBuzz", alightBuzz).put("tripNotice", tripNotice).put("searchHistory", searchHistory)
        put("fareTracking", fareTracking).put("newcomer", newcomer).put("lowVision", lowVision)
        put("freeFood", freeFood).put("women", women).put("adaptiveSport", adaptiveSport)
    }

    companion object {
        fun read(json: JSONObject): Preferences = fromAnswer(resolve(json))

        fun fromAnswer(answer: JSONObject): Preferences =
            with(answer.getJSONObject("saved")) {
                Preferences(
                        walkKmh = getDouble("walkKmh"),
                        stepFree = getBoolean("stepFree"),
                        wheelchair = getBoolean("wheelchair"),
                        fewerStairs = getBoolean("fewerStairs"),
                        noEscalators = getBoolean("noEscalators"),
                        autoSpeed = getBoolean("autoSpeed"),
                        avoidHills = getBoolean("avoidHills"),
                        ignoreHills = getBoolean("ignoreHills"),
                        flatterChanges = getBoolean("flatterChanges"),
                        extraChangeMin = getInt("extraChangeMin"),
                        maxWalkMin = getInt("maxWalkMin"),
                        lessWalking = getBoolean("lessWalking"),
                        fewerChanges = getBoolean("fewerChanges"),
                        lessOutside = getBoolean("lessOutside"),
                        modes =
                            optJSONArray("modes")?.let { a ->
                                (0 until a.length()).mapTo(linkedSetOf()) { a.getString(it) }
                            } ?: transportModes,
                        liveVehicles = getBoolean("liveVehicles"),
                        twoFingerTurn = getBoolean("twoFingerTurn"),
                        alternativeSettings = getBoolean("alternativeSettings"),
                        stations3dMap = getBoolean("stations3dMap"),
                        buildings3d = getBoolean("buildings3d"),
                        firstPerson = getBoolean("firstPerson"),
                        alightBuzz = getBoolean("alightBuzz"),
                        tripNotice = getBoolean("tripNotice"),
                        searchHistory = getBoolean("searchHistory"),
                        fareTracking = getBoolean("fareTracking"),
                        newcomer = getBoolean("newcomer"),
                        lowVision = getBoolean("lowVision"),
                        freeFood = getBoolean("freeFood"),
                        women = getBoolean("women"),
                        adaptiveSport = getBoolean("adaptiveSport"),
                    )
                    .also { it.answer = answer }
            }
    }
}

internal class Settings(private val storage: NativeStorage, context: Context? = null) {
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
        val answer = resolve(storage.savedSettings()?.put("appearance", storage["theme"]))
        prefs = Preferences.fromAnswer(answer)
        overlays = storage["eventsOn"] == "1"
        liquidGlassState.value = storage[NATIVE_LIQUID_GLASS_KEY] == "1"
        savedGlassAppearance.value = GlassAppearance.decode(storage[NATIVE_GLASS_APPEARANCE_KEY])
        previewedGlassAppearance.value = null
        language = storage["app-language"]?.takeIf { it.length in 2..16 } ?: "en"
        theme = answer.getJSONObject("saved").getString("appearance")
        onboarded = storage["onboarding"] == "done"
        val switches = storage.json("app-extensions").optJSONObject("on") ?: JSONObject()
        addons = switches.keys().asSequence().associateWith { switches.optBoolean(it) }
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

    /** Restore hidden layers and broad filters while retaining the event kinds selected in the layer picker. */
    fun applyCommunitySettings(context: Context) {
        val engine = CommunityEngine.of(context).settings
        val groups = communityGroupKeys()
        val hidden = resolve(storage.savedSettings(), layers = groups).getJSONObject("saved").getJSONArray("mapHidden")
        val keys = (0 until hidden.length()).mapTo(mutableSetOf()) { hidden.getString(it) }
        val layers = CommunityLayers(groups.toSet() - keys)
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
        val groups = communityGroupKeys()
        val hidden = JSONArray(groups - layers.on)
        val prior = resolve(old, layers = groups).getJSONObject("saved").getJSONArray("mapHidden")
        if (updated == prefs && prior.toString() == hidden.toString()) return
        prefs = updated
        storage["app-settings"] = updated.encode(old).put("mapHidden", hidden).toString()
    }

    fun update(next: Preferences) {
        val before = prefs
        prefs = Preferences.read(next.encode())
        storage["app-settings"] = prefs.encode(storage.json("app-settings")).toString()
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
        storage[NATIVE_LIQUID_GLASS_KEY] = if (enabled) "1" else null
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
        storage[NATIVE_GLASS_APPEARANCE_KEY] = next.takeUnless { it == GlassAppearance() }?.encode()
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
        val saved = storage.savedSettings()
        if (!prefs.searchHistory) saved?.put("searchHistory", false)
        val answer = resolve(saved, reset = "all")
        prefs = Preferences.fromAnswer(answer)
        storage["app-settings"] = prefs.encode().toString()
        rememberTimeMode(false)
        chooseTheme(answer.getJSONObject("saved").getString("appearance"))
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

    fun forgetLocation() {
        storage["lastLocation"] = null
    }

    fun rememberLocation(latitude: Double, longitude: Double) {
        if (longitude !in 5.7..10.7 || latitude !in 45.6..48.0) return
        storage["lastLocation"] =
            JSONArray().put(round(longitude * 10000) / 10000).put(round(latitude * 10000) / 10000).toString()
    }
}
