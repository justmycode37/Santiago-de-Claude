package app.omniroute.santiago.stations

import androidx.compose.runtime.Composable
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import app.omniroute.santiago.indoor.IndoorSession
import app.omniroute.santiago.kante.StationIdentity
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.tr
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** Resting detents of the floating station sheet, mirroring `Snap` in `apps/web/src/station-view.ts`. */
internal enum class StationSheetSnap {
    PEEK,
    HALF,
    FULL;

    fun next(): StationSheetSnap =
        when (this) {
            PEEK -> HALF
            HALF -> FULL
            FULL -> PEEK
        }
}

private val BARE_NUMERIC_LEVEL_RE =
    Regex("""^(?:level|ebene|niveau|livello)\s*[-−–+]?\d+(?:\.\d+)?$""", RegexOption.IGNORE_CASE)

/**
 * Formats the number of a floor to one decimal place with proper plus/minus signs (`+1`, `0`, `−0.5`, `−2`), matching
 * web `levelExact`.
 */
internal fun formatLevelTag(level: Double): String {
    val r = (level * 10.0).roundToInt() / 10.0
    if (abs(r) < 1e-6) return "0"
    val whole = r.roundToInt()
    val mag = if (abs(r - whole) < 1e-6) abs(whole).toString() else abs(r).toString()
    return if (r > 0) "+$mag" else "−$mag"
}

/** What the signs in the station call a level, a floor or a place near one. The survey has ids of its own. */
internal fun List<Station3D.Level>.tag(level: Double): String {
    val near = minByOrNull { abs(it.id - level) } ?: return formatLevelTag(level)
    return formatLevelTag(near.number + level - near.id)
}

internal fun isBareNumericLevelName(name: String): Boolean = BARE_NUMERIC_LEVEL_RE.matches(name.trim())

/**
 * Display text for a 3D floor slab edge label (`0 · Niveau de la rue`, `−1 · Niveau inférieur`, `Niveau 1`). Never
 * stutters `+1 · Niveau 1` when the model's level name is already just `"Level 1"`.
 */
internal fun formatFloorSlabLabel(level: Station3D.Level, language: String): String {
    val tag = formatLevelTag(level.number)
    val raw = level.name.trim()
    if (raw.isEmpty()) {
        val fallback = "Level ${tag.removePrefix("+")}"
        return translateStationLevelName(fallback, language) ?: fallback
    }
    if (isBareNumericLevelName(raw)) {
        return translateStationLevelName(raw, language) ?: raw
    }
    val translated = translateStationLevelName(raw, language) ?: raw
    return "$tag · $translated"
}

/** Display text for a floor chip (`0 · Niveau de la rue`, `−1 · Niveau inférieur`, `Niveau 1`). */
internal fun formatFloorChipLabel(
    level: Station3D.Level,
    language: String,
    levelTemplate: String = "Level {1}",
): String {
    val raw = level.name.trim()
    if (raw.isEmpty()) return levelTemplate.replace("{1}", RouterWords.levelShort(level.number))
    val translated = translateStationLevelName(raw, language) ?: raw
    return if (isBareNumericLevelName(raw)) translated else "${formatLevelTag(level.number)} · $translated"
}

/** Real model floor IDs traversed by [route] (including intermediate floors passed by lifts/escalators). */
internal fun routeUsedFloorIds(levels: List<Station3D.Level>, route: StationRouter.Route?): Set<Double> {
    if (route == null || route.points.isEmpty()) return emptySet()
    if (levels.isEmpty()) return route.points.map { it.level.roundToInt().toDouble() }.toSet()
    fun snapId(lv: Double): Double = levels.minByOrNull { abs(it.id - lv) }?.id ?: lv
    val out = LinkedHashSet<Double>()
    val pts = route.points
    for (i in pts.indices) {
        val a = snapId(pts[i].level)
        val b = if (i + 1 < pts.size) snapId(pts[i + 1].level) else a
        val lo = min(a, b) - 0.05
        val hi = max(a, b) + 0.05
        for (l in levels) if (l.id in lo..hi) out.add(l.id)
    }
    return out
}

internal data class RailFloorItem(
    val level: Station3D.Level,
    val tag: String,
    val displayName: String,
    val usedByRoute: Boolean,
    val isFocused: Boolean,
    val isHere: Boolean,
    val probability: Float,
    val isActiveContext: Boolean = false,
)

/**
 * Selects the floors shown in the right-hand floor rail, ordered from highest to lowest, mirroring `floorsRail` in
 * `apps/web/src/station-view.ts`: when a route is active on a multi-storey complex, prioritizes the route's floors
 * (plus any focused, active-context, or indoor-detected floor) so relevant floors are always immediately reachable
 * without scrolling past unused upper terraces.
 */
internal fun selectRailFloors(
    levels: List<Station3D.Level>,
    route: StationRouter.Route?,
    focusLevel: Double?,
    indoorShown: IndoorSession.Shown?,
    showAll: Boolean = false,
    language: String = "en",
    levelTemplate: String = "Level {1}",
    activeFloorLevel: Double? = null,
): List<RailFloorItem> {
    if (levels.isEmpty()) return emptyList()
    val used = routeUsedFloorIds(levels, route)
    val hereId = indoorShown?.level?.let { lv -> levels.minByOrNull { abs(it.id - lv) }?.id }
    val activeId = activeFloorLevel?.let { lv -> levels.minByOrNull { abs(it.id - lv) }?.id }
    val probs = indoorShown?.levelProbs.orEmpty()
    val sorted = levels.sortedByDescending { it.id }
    val items = sorted.map { lv ->
        val raw = lv.name.trim()
        val trName = if (raw.isEmpty()) "" else (translateStationLevelName(raw, language) ?: raw)
        val fullName =
            when {
                trName.isEmpty() -> levelTemplate.replace("{1}", formatLevelTag(lv.number))
                isBareNumericLevelName(raw) -> trName
                else -> "${levelTemplate.replace("{1}", formatLevelTag(lv.number))}, $trName"
            }
        val prob = probs.firstOrNull { abs(it.first - lv.id) < 0.35 }?.second?.toFloat()?.coerceIn(0f, 1f) ?: 0f
        val focused = focusLevel != null && abs(focusLevel - lv.id) < 0.05
        RailFloorItem(
            level = lv,
            tag = formatLevelTag(lv.number),
            displayName = fullName,
            usedByRoute = lv.id in used,
            isFocused = focused,
            isHere = hereId != null && abs(hereId - lv.id) < 0.05,
            probability = prob,
            isActiveContext = !focused && activeId != null && abs(activeId - lv.id) < 0.05,
        )
    }
    if (showAll || route == null || used.isEmpty() || items.size <= 4) return items
    val filtered = items.filter { it.usedByRoute || it.isFocused || it.isHere || it.isActiveContext }
    return filtered.ifEmpty { items }
}

internal const val ENDPOINT_ROLE_NONE = 0
internal const val ENDPOINT_ROLE_START = 1
internal const val ENDPOINT_ROLE_END = 2

internal data class DisplayLabel(
    val rawText: String,
    val displayText: String,
    val visualKind: String,
    val x: Double,
    val y: Double,
    val z: Double,
    val level: Double,
    val priority: Int,
    val maxDistance: Double,
    val distToRouteM: Double,
    val baseY: Double = Double.NaN,
    val endpointRole: Int = ENDPOINT_ROLE_NONE,
    /** The closed room it is in, whose own walls do not hide it (-1: none). */
    val room: Int = -1,
) {
    val shownText = if (displayText.length > 36) displayText.take(35).trimEnd() + "…" else displayText
    val layoutKey = "$visualKind|$shownText"
}

/** Horizontal distance in metres from model point `(mx, my)` to [route]'s polyline. */
internal fun horizontalDistanceToRouteM(mx: Double, my: Double, route: StationRouter.Route?): Double {
    val pts = route?.points ?: return Double.POSITIVE_INFINITY
    if (pts.isEmpty()) return Double.POSITIVE_INFINITY
    if (pts.size == 1) return hypot(mx - pts[0].x, my - pts[0].y)
    var best = Double.POSITIVE_INFINITY
    for (i in 0 until pts.size - 1) {
        val a = pts[i]
        val b = pts[i + 1]
        val dx = b.x - a.x
        val dy = b.y - a.y
        val l2 = dx * dx + dy * dy
        val t = if (l2 > 1e-9) (((mx - a.x) * dx + (my - a.y) * dy) / l2).coerceIn(0.0, 1.0) else 0.0
        val d = hypot(mx - (a.x + dx * t), my - (a.y + dy * t))
        if (d < best) best = d
    }
    return best
}

private data class EndpointAnchor(
    val x: Double,
    val y: Double,
    val z: Double,
    val level: Double,
    val baseY: Double = Double.NaN,
)

internal fun isSelectedEndpointVisualKind(visualKind: String): Boolean =
    visualKind == "platform-selected" ||
        visualKind == "entrance-selected" ||
        visualKind == "endpoint-start" ||
        visualKind == "endpoint-end"

internal fun formatEndpointPlatformLabel(
    rawRef: String,
    sector: String?,
    stopMode: String?,
    isTrainPlatform: Boolean,
    includeSector: Boolean,
    language: String,
): String {
    val ref = rawRef.trim()
    val base =
        if (StationIdentity.prefixed(ref)) {
            translateStationEntranceName(ref, language) ?: ref
        } else {
            val template =
                when {
                    stopMode == "ferry" || stopMode == "boat" -> "Pier {1}"
                    !isTrainPlatform && (stopMode == "bus" || stopMode == "tram") -> "Bay {1}"
                    else -> "Platform {1}"
                }
            translateStationUiString(template, language).replace("{1}", ref)
        }
    val sec = sector?.trim()?.takeIf { includeSector && it.isNotEmpty() }
    return if (sec != null) "$base · $sec" else base
}

internal fun formatCoordinateEndpointLabel(
    point: StationPoint.Coordinate,
    isDestination: Boolean,
    language: String,
): String {
    val raw = point.label?.trim().orEmpty()
    if (raw.isEmpty()) {
        return translateStationUiString(if (isDestination) "Destination" else "Start", language)
    }
    return when (raw) {
        "Entrance",
        "Start",
        "Destination",
        "Your location",
        "Where you are",
        "Dropped pin",
        "Map centre" -> translateStationUiString(raw, language)
        else -> translateStationEntranceName(raw, language) ?: raw
    }
}

private fun singlePointAnchor(
    model: Station3D.Model?,
    point: StationPoint?,
    hasMatchingSceneLabel: Boolean,
): EndpointAnchor? {
    if (model == null || point == null) return null
    return when (point) {
        is StationPoint.Platform -> {
            val key = StationRouter.platformKey(point.ref)
            if (key.isEmpty()) return null
            val stop =
                model.stops.firstOrNull { it.isTrain && StationRouter.platformKey(it.ref) == key }
                    ?: model.stops.firstOrNull { StationRouter.platformKey(it.ref) == key }
            val lv = stop?.level ?: 0.0
            val bz = model.z(lv)
            val secKey = point.sector?.let { StationTrain.sectorKey(it) }?.takeIf { it.isNotEmpty() }
            if (secKey != null) {
                val span =
                    model.sectorSpans.firstOrNull {
                        StationRouter.platformKey(it.ref) == key && StationTrain.sectorKey(it.name) == secKey
                    }
                val xy =
                    span?.let { XY((it.a.x + it.b.x) * 0.5, (it.a.y + it.b.y) * 0.5) }
                        ?: model.sectors
                            .firstOrNull {
                                StationRouter.platformKey(it.ref) == key &&
                                    StationTrain.sectorKey(it.name) == secKey &&
                                    it.xy != null
                            }
                            ?.xy
                if (xy != null) return EndpointAnchor(xy.x, bz + 2.2, -xy.y, lv, bz)
            }
            if (hasMatchingSceneLabel) return null
            val areaRing =
                model.areas
                    .firstOrNull {
                        it.kind == Station3D.AreaKind.PLATFORM &&
                            it.ring.size >= 3 &&
                            it.refs.any { r -> StationRouter.platformKey(r) == key }
                    }
                    ?.ring
            val xy =
                areaRing?.let { ring -> XY(ring.sumOf { it.x } / ring.size, ring.sumOf { it.y } / ring.size) }
                    ?: stop?.xy
            xy?.let { EndpointAnchor(it.x, bz + 2.2, -it.y, lv, bz) }
        }
        is StationPoint.Entrance -> {
            if (hasMatchingSceneLabel) return null
            val en = model.entrances.firstOrNull { it.name.equals(point.name, ignoreCase = true) } ?: return null
            val bz = model.z(en.level)
            EndpointAnchor(en.xy.x, bz + 3.2, -en.xy.y, en.level, bz)
        }
        is StationPoint.Coordinate -> {
            val xy = model.toLocal(point.latitude, point.longitude)
            if (hypot(xy.x, xy.y) > 1200.0) return null
            val lv = point.level ?: 0.0
            val bz = model.z(lv)
            EndpointAnchor(xy.x, bz + 2.2, -xy.y, lv, bz)
        }
    }
}

/**
 * Classifies, translates, filters, and prioritizes 3D scene labels so:
 * - actual route start/end locations (especially the target rail platform, anchored directly to the arrival/departure
 *   point even when the island platform's static centroid is far off-screen) win screen space without duplicate pills;
 * - selected/recommended coaches, sectors, and rail platforms on route-used floors follow cleanly;
 * - stacked floors carry clear floor names (`level`);
 * - bus/tram bays on unused roofs (`W, V, U, T, S, R` on Bern Level +2) and distant entrances on unrelated buildings
 *   (`Generationenhaus (edge F)` 78 m across Bahnhofplatz) do not clutter an indoor rail route;
 * - generic English words in entrance and place signs translate offline while shop/brand proper nouns (`room`) stay
 *   untouched.
 */
internal fun prepareDisplayLabels(
    sceneLabels: List<SceneLabel>,
    trainLabels: List<SceneLabel>,
    model: Station3D.Model?,
    route: StationRouter.Route?,
    from: StationPoint?,
    to: StationPoint?,
    focusLevel: Double?,
    allFloors: Boolean,
    frameWhole: Boolean,
    step: Int?,
    playing: Boolean,
    pov: Boolean,
    language: String,
    boardingFloor: Double? = null,
): List<DisplayLabel> {
    val levels = model?.levels.orEmpty()
    val trainKeys: Set<String> =
        model?.platformRefs.orEmpty().map { StationRouter.platformKey(it) }.filter { it.isNotEmpty() }.toSet()

    fun isTrainStop(key: String?, mode: String?): Boolean =
        key != null &&
            when {
                mode != null -> mode == "train"
                trainKeys.isNotEmpty() -> key in trainKeys
                else -> key.any { it.isDigit() }
            }

    val toPlatRef =
        (to as? StationPoint.Platform)?.ref?.takeIf { it.isNotBlank() }
            ?: route?.toStop?.ref?.takeIf { it.isNotBlank() }
    val toPlatKey = toPlatRef?.let { StationRouter.platformKey(it) }?.takeIf { it.isNotEmpty() }
    val toPlatSector = (to as? StationPoint.Platform)?.sector?.takeIf { it.isNotBlank() }
    val toStopMode =
        route?.toStop?.mode
            ?: toPlatKey?.let { key -> model?.stops?.firstOrNull { StationRouter.platformKey(it.ref) == key }?.mode }
    val toIsRail = isTrainStop(toPlatKey, toStopMode)

    val fromPlatRef =
        (from as? StationPoint.Platform)?.ref?.takeIf { it.isNotBlank() }
            ?: route?.fromStop?.ref?.takeIf { it.isNotBlank() }
    val fromPlatKey = fromPlatRef?.let { StationRouter.platformKey(it) }?.takeIf { it.isNotEmpty() }
    val fromPlatSector = (from as? StationPoint.Platform)?.sector?.takeIf { it.isNotBlank() }
    val fromStopMode =
        route?.fromStop?.mode
            ?: fromPlatKey?.let { key -> model?.stops?.firstOrNull { StationRouter.platformKey(it.ref) == key }?.mode }
    val fromIsRail = isTrainStop(fromPlatKey, fromStopMode)

    val toEntranceName = (to as? StationPoint.Entrance)?.name?.takeIf { it.isNotBlank() }
    val fromEntranceName = (from as? StationPoint.Entrance)?.name?.takeIf { it.isNotBlank() }
    val hasTrainSectorLabels = trainLabels.any { it.kind == "sector" }

    val hasRouteWay = route != null && !route.same && route.points.isNotEmpty()
    fun matchesBoardingFloor(lv: Double): Boolean = boardingFloor == null || abs(lv - boardingFloor) <= 0.25

    val rawToPlatMatches =
        if (toPlatKey != null) {
            sceneLabels.filter {
                it.kind == "platform" &&
                    matchesBoardingFloor(it.level) &&
                    toPlatKey in StationIdentity.signKeys(it.text)
            }
        } else emptyList()
    val rawFromPlatMatches =
        if (fromPlatKey != null) {
            sceneLabels.filter {
                it.kind == "platform" &&
                    matchesBoardingFloor(it.level) &&
                    fromPlatKey in StationIdentity.signKeys(it.text)
            }
        } else emptyList()
    val rawToEntrMatches =
        if (toEntranceName != null) {
            sceneLabels.filter {
                it.kind == "entrance" &&
                    matchesBoardingFloor(it.level) &&
                    it.text.equals(toEntranceName, ignoreCase = true)
            }
        } else emptyList()
    val rawFromEntrMatches =
        if (fromEntranceName != null) {
            sceneLabels.filter {
                it.kind == "entrance" &&
                    matchesBoardingFloor(it.level) &&
                    it.text.equals(fromEntranceName, ignoreCase = true)
            }
        } else emptyList()

    val endAnchor: EndpointAnchor? =
        when {
            frameWhole -> null
            hasRouteWay -> {
                val ePt = route.points.last()
                val eBase = model?.z(ePt.level) ?: 0.0
                EndpointAnchor(ePt.x, eBase + if (pov) 2.2 else 4.95, -ePt.y, ePt.level, eBase)
            }
            route == null ->
                singlePointAnchor(
                    model = model,
                    point = to,
                    hasMatchingSceneLabel = rawToPlatMatches.isNotEmpty() || rawToEntrMatches.isNotEmpty(),
                )
            else -> null
        }
    val startAnchor: EndpointAnchor? =
        when {
            frameWhole -> null
            hasRouteWay -> {
                val sPt = route.points.first()
                val sBase = model?.z(sPt.level) ?: 0.0
                EndpointAnchor(sPt.x, sBase + if (pov) 2.2 else 1.35, -sPt.y, sPt.level, sBase)
            }
            route == null && to == null ->
                singlePointAnchor(
                    model = model,
                    point = from,
                    hasMatchingSceneLabel = rawFromPlatMatches.isNotEmpty() || rawFromEntrMatches.isNotEmpty(),
                )
            else -> null
        }

    fun nearestSceneLabel(
        candidates: List<SceneLabel>,
        anchor: EndpointAnchor?,
        exclude: SceneLabel? = null,
    ): SceneLabel? {
        val pool = if (exclude == null) candidates else candidates.filter { it !== exclude }
        if (pool.isEmpty()) return null
        if (anchor == null) return pool.first()
        return pool.minByOrNull { hypot(it.x - anchor.x, it.z - anchor.z) }
    }

    val primaryToPlatLabel = if (!frameWhole) nearestSceneLabel(rawToPlatMatches, endAnchor) else null
    val primaryFromPlatLabel =
        if (!frameWhole && (fromPlatKey != toPlatKey || hasRouteWay)) {
            nearestSceneLabel(rawFromPlatMatches, startAnchor, exclude = primaryToPlatLabel)
        } else null
    val primaryToEntrLabel = if (!frameWhole) nearestSceneLabel(rawToEntrMatches, endAnchor) else null
    val primaryFromEntrLabel =
        if (!frameWhole && (!fromEntranceName.equals(toEntranceName, ignoreCase = true) || hasRouteWay)) {
            nearestSceneLabel(rawFromEntrMatches, startAnchor, exclude = primaryToEntrLabel)
        } else null

    val usedFloors = routeUsedFloorIds(levels, route)
    val hasActiveRoute = route != null && !route.same && !frameWhole && focusLevel == null
    fun isOnUsedFloor(lv: Double): Boolean {
        if (usedFloors.isEmpty()) return true
        val snapped = levels.minByOrNull { abs(it.id - lv) }?.id ?: lv
        return usedFloors.any { abs(it - snapped) < 0.26 }
    }

    var emittedToEndpoint = false
    var emittedFromEndpoint = false
    val out = ArrayList<DisplayLabel>(sceneLabels.size + trainLabels.size + 2)
    for (l in sceneLabels + trainLabels) {
        if (l.text.isBlank() && l.kind != "level") continue
        if (pov && l.kind == "level") continue
        // The train view keeps the decks beneath the platform visible. Their
        // projected shop signs must not appear to be labels on the coaches.
        if (boardingFloor != null && (l.kind == "room" || abs(l.level - boardingFloor) > 0.25)) continue
        val mx = l.x
        val my = -l.z
        val distM = horizontalDistanceToRouteM(mx, my, route)
        val onUsedFloor = isOnUsedFloor(l.level)

        when (l.kind) {
            "coach-selected" ->
                out.add(
                    DisplayLabel(
                        l.text,
                        l.text,
                        "coach-selected",
                        l.x,
                        l.y,
                        l.z,
                        l.level,
                        priority = 105,
                        maxDistance = 600.0,
                        distToRouteM = distM,
                        room = l.room,
                    ),
                )
            "coach-pick" ->
                out.add(
                    DisplayLabel(
                        l.text,
                        l.text,
                        "coach-pick",
                        l.x,
                        l.y,
                        l.z,
                        l.level,
                        priority = 92,
                        maxDistance = 560.0,
                        distToRouteM = distM,
                        room = l.room,
                    ),
                )
            "sector" ->
                out.add(
                    DisplayLabel(
                        l.text,
                        l.text,
                        "sector",
                        l.x,
                        l.y,
                        l.z,
                        l.level,
                        priority = 86,
                        maxDistance = 500.0,
                        distToRouteM = distM,
                        room = l.room,
                    ),
                )
            "coach" ->
                out.add(
                    DisplayLabel(
                        l.text,
                        l.text,
                        "coach",
                        l.x,
                        l.y,
                        l.z,
                        l.level,
                        priority = 48,
                        maxDistance = 260.0,
                        distToRouteM = distM,
                        room = l.room,
                    ),
                )
            "platform" -> {
                val tokens = StationIdentity.signKeys(l.text)
                val matchesTo = toPlatKey != null && toPlatKey in tokens
                val matchesFrom = fromPlatKey != null && fromPlatKey in tokens
                val isTrainPlat =
                    when {
                        trainKeys.isNotEmpty() -> tokens.any { it in trainKeys }
                        else -> tokens.any { tok -> tok.any { it.isDigit() } }
                    }
                if (l === primaryToPlatLabel && toPlatRef != null) {
                    val anchor = endAnchor
                    val disp =
                        formatEndpointPlatformLabel(
                            rawRef = toPlatRef,
                            sector = toPlatSector,
                            stopMode = toStopMode,
                            isTrainPlatform = toIsRail || isTrainPlat,
                            includeSector = !hasTrainSectorLabels,
                            language = language,
                        )
                    emittedToEndpoint = true
                    out.add(
                        DisplayLabel(
                            rawText = l.text,
                            displayText = disp,
                            visualKind = "platform-selected",
                            x = anchor?.x ?: l.x,
                            y = anchor?.y ?: l.y,
                            z = anchor?.z ?: l.z,
                            level = anchor?.level ?: l.level,
                            priority = if (toIsRail || isTrainPlat) 102 else 100,
                            maxDistance = 1e9,
                            distToRouteM = 0.0,
                            baseY = anchor?.baseY ?: Double.NaN,
                            endpointRole = ENDPOINT_ROLE_END,
                        ),
                    )
                } else if (l === primaryFromPlatLabel && fromPlatRef != null) {
                    val anchor = startAnchor
                    val disp =
                        formatEndpointPlatformLabel(
                            rawRef = fromPlatRef,
                            sector = fromPlatSector,
                            stopMode = fromStopMode,
                            isTrainPlatform = fromIsRail || isTrainPlat,
                            includeSector = !hasTrainSectorLabels,
                            language = language,
                        )
                    emittedFromEndpoint = true
                    out.add(
                        DisplayLabel(
                            rawText = l.text,
                            displayText = disp,
                            visualKind = "platform-selected",
                            x = anchor?.x ?: l.x,
                            y = anchor?.y ?: l.y,
                            z = anchor?.z ?: l.z,
                            level = anchor?.level ?: l.level,
                            priority = if (fromIsRail || isTrainPlat) 98 else 96,
                            maxDistance = 1e9,
                            distToRouteM = 0.0,
                            baseY = anchor?.baseY ?: Double.NaN,
                            endpointRole = ENDPOINT_ROLE_START,
                        ),
                    )
                } else if (matchesTo || matchesFrom) {
                    if (!frameWhole) continue
                    val prio =
                        if (matchesTo) (if (toIsRail || isTrainPlat) 102 else 100)
                        else (if (fromIsRail || isTrainPlat) 98 else 96)
                    out.add(
                        DisplayLabel(
                            rawText = l.text,
                            displayText = l.text,
                            visualKind = "platform-selected",
                            x = l.x,
                            y = l.y,
                            z = l.z,
                            level = l.level,
                            priority = prio,
                            maxDistance = 1e9,
                            distToRouteM = 0.0,
                            endpointRole = if (matchesTo) ENDPOINT_ROLE_END else ENDPOINT_ROLE_START,
                        ),
                    )
                } else if (isTrainPlat) {
                    if (playing && !onUsedFloor) continue
                    val prio = if (onUsedFloor) 78 else 56
                    out.add(
                        DisplayLabel(
                            l.text,
                            l.text,
                            "platform",
                            l.x,
                            l.y,
                            l.z,
                            l.level,
                            priority = prio,
                            maxDistance = 1e9,
                            distToRouteM = distM,
                            room = l.room,
                        ),
                    )
                } else {
                    // Non-train bus/tram bay letters (e.g. Bern PostAuto W..R on Level +2, Bahnhofplatz A..N):
                    // never allowed to clutter or override rail platforms on an active route.
                    if (hasActiveRoute && (!onUsedFloor || distM > 38.0)) continue
                    if (playing || step != null) continue
                    out.add(
                        DisplayLabel(
                            l.text,
                            l.text,
                            "bay",
                            l.x,
                            l.y,
                            l.z,
                            l.level,
                            priority = 24,
                            maxDistance = 210.0,
                            distToRouteM = distM,
                            room = l.room,
                        ),
                    )
                }
            }
            "level" -> {
                if (hasActiveRoute && !allFloors && !onUsedFloor) continue
                val prio = if (onUsedFloor) 66 else 44
                val text = levels.firstOrNull { it.id == l.level }?.let { formatFloorSlabLabel(it, language) } ?: l.text
                out.add(
                    DisplayLabel(
                        l.text,
                        text,
                        "level",
                        l.x,
                        l.y,
                        l.z,
                        l.level,
                        priority = prio,
                        maxDistance = 1400.0,
                        distToRouteM = distM,
                        room = l.room,
                    ),
                )
            }
            "entrance" -> {
                val matchesTo = toEntranceName != null && l.text.equals(toEntranceName, ignoreCase = true)
                val matchesFrom = fromEntranceName != null && l.text.equals(fromEntranceName, ignoreCase = true)
                val isEndpoint = matchesTo || matchesFrom
                if (!isEndpoint) {
                    if (playing) continue
                    if (hasActiveRoute && (!onUsedFloor || distM > 48.0)) continue
                }
                val text = translateStationEntranceName(l.text, language) ?: l.text
                if (l === primaryToEntrLabel) {
                    val anchor = endAnchor
                    emittedToEndpoint = true
                    out.add(
                        DisplayLabel(
                            rawText = l.text,
                            displayText = text,
                            visualKind = "entrance-selected",
                            x = anchor?.x ?: l.x,
                            y = anchor?.y ?: l.y,
                            z = anchor?.z ?: l.z,
                            level = anchor?.level ?: l.level,
                            priority = 100,
                            maxDistance = 1e9,
                            distToRouteM = 0.0,
                            baseY = anchor?.baseY ?: Double.NaN,
                            endpointRole = ENDPOINT_ROLE_END,
                        ),
                    )
                } else if (l === primaryFromEntrLabel) {
                    val anchor = startAnchor
                    emittedFromEndpoint = true
                    out.add(
                        DisplayLabel(
                            rawText = l.text,
                            displayText = text,
                            visualKind = "entrance-selected",
                            x = anchor?.x ?: l.x,
                            y = anchor?.y ?: l.y,
                            z = anchor?.z ?: l.z,
                            level = anchor?.level ?: l.level,
                            priority = 96,
                            maxDistance = 1e9,
                            distToRouteM = 0.0,
                            baseY = anchor?.baseY ?: Double.NaN,
                            endpointRole = ENDPOINT_ROLE_START,
                        ),
                    )
                } else if (isEndpoint) {
                    if (!frameWhole) continue
                    out.add(
                        DisplayLabel(
                            rawText = l.text,
                            displayText = text,
                            visualKind = "entrance-selected",
                            x = l.x,
                            y = l.y,
                            z = l.z,
                            level = l.level,
                            priority = if (matchesTo) 100 else 96,
                            maxDistance = 1e9,
                            distToRouteM = 0.0,
                            endpointRole = if (matchesTo) ENDPOINT_ROLE_END else ENDPOINT_ROLE_START,
                        ),
                    )
                } else {
                    val prio = if (onUsedFloor) 35 else 26
                    out.add(
                        DisplayLabel(
                            l.text,
                            text,
                            "entrance",
                            l.x,
                            l.y,
                            l.z,
                            l.level,
                            priority = prio,
                            maxDistance = 520.0,
                            distToRouteM = distM,
                            room = l.room,
                        ),
                    )
                }
            }
            "platform-sector",
            "facility",
            "landmark" -> {
                if (playing) continue
                val sector = l.kind == "platform-sector"
                if (sector && hasTrainSectorLabels) continue
                val building = l.kind == "landmark"
                if (hasActiveRoute && (!onUsedFloor && !building || distM > if (building) 60.0 else 46.0)) continue
                val text =
                    if (l.kind == "facility") translateStationUiString(facilityName(l.text), language) else l.text
                out.add(
                    DisplayLabel(
                        l.text,
                        text,
                        if (sector) "sector" else if (building) "room" else "place",
                        l.x,
                        l.y,
                        l.z,
                        l.level,
                        priority = if (sector) 25 else if (building) 20 else 40,
                        maxDistance = if (sector) 140.0 else if (building) 220.0 else 160.0,
                        distToRouteM = distM,
                        room = l.room,
                    ),
                )
            }
            "place" -> {
                if (playing) continue
                if (hasActiveRoute && (!onUsedFloor || distM > 46.0)) continue
                val text = translateStationLevelName(l.text, language) ?: l.text
                out.add(
                    DisplayLabel(
                        l.text,
                        text,
                        "place",
                        l.x,
                        l.y,
                        l.z,
                        l.level,
                        priority = if (onUsedFloor) 38 else 28,
                        maxDistance = 460.0,
                        distToRouteM = distM,
                        room = l.room,
                    ),
                )
            }
            else -> {
                // Shops and rooms: proper brand names stay untouched and only show close up.
                if (playing || (hasActiveRoute && (!onUsedFloor || distM > 32.0))) continue
                out.add(
                    DisplayLabel(
                        l.text,
                        l.text,
                        "room",
                        l.x,
                        l.y,
                        l.z,
                        l.level,
                        priority = 14,
                        maxDistance = 145.0,
                        distToRouteM = distM,
                        room = l.room,
                    ),
                )
            }
        }
    }

    if (!frameWhole && !emittedToEndpoint && endAnchor != null && matchesBoardingFloor(endAnchor.level)) {
        when {
            toPlatRef != null -> {
                val disp =
                    formatEndpointPlatformLabel(
                        rawRef = toPlatRef,
                        sector = toPlatSector,
                        stopMode = toStopMode,
                        isTrainPlatform = toIsRail,
                        includeSector = !hasTrainSectorLabels,
                        language = language,
                    )
                out.add(
                    DisplayLabel(
                        rawText = toPlatRef,
                        displayText = disp,
                        visualKind = "platform-selected",
                        x = endAnchor.x,
                        y = endAnchor.y,
                        z = endAnchor.z,
                        level = endAnchor.level,
                        priority = if (toIsRail) 102 else 100,
                        maxDistance = 1e9,
                        distToRouteM = 0.0,
                        baseY = endAnchor.baseY,
                        endpointRole = ENDPOINT_ROLE_END,
                    ),
                )
            }
            toEntranceName != null -> {
                val disp = translateStationEntranceName(toEntranceName, language) ?: toEntranceName
                out.add(
                    DisplayLabel(
                        rawText = toEntranceName,
                        displayText = disp,
                        visualKind = "entrance-selected",
                        x = endAnchor.x,
                        y = endAnchor.y,
                        z = endAnchor.z,
                        level = endAnchor.level,
                        priority = 100,
                        maxDistance = 1e9,
                        distToRouteM = 0.0,
                        baseY = endAnchor.baseY,
                        endpointRole = ENDPOINT_ROLE_END,
                    ),
                )
            }
            to is StationPoint.Coordinate -> {
                val disp = formatCoordinateEndpointLabel(to, isDestination = true, language = language)
                val raw = to.label?.trim()?.takeIf { it.isNotEmpty() } ?: disp
                out.add(
                    DisplayLabel(
                        rawText = raw,
                        displayText = disp,
                        visualKind = "endpoint-end",
                        x = endAnchor.x,
                        y = endAnchor.y,
                        z = endAnchor.z,
                        level = endAnchor.level,
                        priority = 100,
                        maxDistance = 1e9,
                        distToRouteM = 0.0,
                        baseY = endAnchor.baseY,
                        endpointRole = ENDPOINT_ROLE_END,
                    ),
                )
            }
        }
    }

    if (!frameWhole && !emittedFromEndpoint && startAnchor != null && matchesBoardingFloor(startAnchor.level)) {
        when {
            fromPlatRef != null && (fromPlatKey != toPlatKey || hasRouteWay) -> {
                val disp =
                    formatEndpointPlatformLabel(
                        rawRef = fromPlatRef,
                        sector = fromPlatSector,
                        stopMode = fromStopMode,
                        isTrainPlatform = fromIsRail,
                        includeSector = !hasTrainSectorLabels,
                        language = language,
                    )
                out.add(
                    DisplayLabel(
                        rawText = fromPlatRef,
                        displayText = disp,
                        visualKind = "platform-selected",
                        x = startAnchor.x,
                        y = startAnchor.y,
                        z = startAnchor.z,
                        level = startAnchor.level,
                        priority = if (fromIsRail) 98 else 96,
                        maxDistance = 1e9,
                        distToRouteM = 0.0,
                        baseY = startAnchor.baseY,
                        endpointRole = ENDPOINT_ROLE_START,
                    ),
                )
            }
            fromEntranceName != null &&
                (!fromEntranceName.equals(toEntranceName, ignoreCase = true) || hasRouteWay) -> {
                val disp = translateStationEntranceName(fromEntranceName, language) ?: fromEntranceName
                out.add(
                    DisplayLabel(
                        rawText = fromEntranceName,
                        displayText = disp,
                        visualKind = "entrance-selected",
                        x = startAnchor.x,
                        y = startAnchor.y,
                        z = startAnchor.z,
                        level = startAnchor.level,
                        priority = 96,
                        maxDistance = 1e9,
                        distToRouteM = 0.0,
                        baseY = startAnchor.baseY,
                        endpointRole = ENDPOINT_ROLE_START,
                    ),
                )
            }
            from is StationPoint.Coordinate -> {
                val disp = formatCoordinateEndpointLabel(from, isDestination = false, language = language)
                val raw = from.label?.trim()?.takeIf { it.isNotEmpty() } ?: disp
                out.add(
                    DisplayLabel(
                        rawText = raw,
                        displayText = disp,
                        visualKind = "endpoint-start",
                        x = startAnchor.x,
                        y = startAnchor.y,
                        z = startAnchor.z,
                        level = startAnchor.level,
                        priority = 96,
                        maxDistance = 1e9,
                        distToRouteM = 0.0,
                        baseY = startAnchor.baseY,
                        endpointRole = ENDPOINT_ROLE_START,
                    ),
                )
            }
        }
    }

    return out.sortedWith(
        compareByDescending<DisplayLabel> { it.priority }
            .thenBy { if (it.distToRouteM.isFinite()) it.distToRouteM else 1e9 },
    )
}

internal fun labelCapForState(
    hasRoute: Boolean,
    frameWhole: Boolean,
    step: Int?,
    playing: Boolean,
    pov: Boolean,
): Int =
    when {
        playing || pov -> 10
        step != null -> 16
        hasRoute && !frameWhole -> 22
        else -> 36
    }

/** Converts an overlay widget's root bounds into viewport-local pixel space and inflates by [clearancePx]. */
internal fun expandObstacleRect(
    boundsInRoot: Rect,
    viewportOriginInRoot: Offset,
    clearancePx: Float,
): Rect {
    if (boundsInRoot.width <= 0.5f || boundsInRoot.height <= 0.5f) return Rect.Zero
    return Rect(
        left = boundsInRoot.left - viewportOriginInRoot.x - clearancePx,
        top = boundsInRoot.top - viewportOriginInRoot.y - clearancePx,
        right = boundsInRoot.right - viewportOriginInRoot.x + clearancePx,
        bottom = boundsInRoot.bottom - viewportOriginInRoot.y + clearancePx,
    )
}

/**
 * True when [rect] lies wholly inside the viewport (respecting [edgePadPx]) AND does not overlap any floating UI
 * control, header, floor rail, or bottom card in [obstacles].
 */
internal fun labelFitsInViewport(
    rect: Rect,
    width: Float,
    height: Float,
    edgePadPx: Float = 0f,
    obstacles: List<Rect> = emptyList(),
): Boolean {
    if (width <= 2f * edgePadPx || height <= 2f * edgePadPx) return false
    if (
        !labelFits(
            rect.left - edgePadPx,
            rect.top - edgePadPx,
            rect.right + edgePadPx,
            rect.bottom + edgePadPx,
            width,
            height,
        )
    ) {
        return false
    }
    return obstacles.none { !it.isEmpty && it.overlaps(rect) }
}

/** Screen-space keep-out envelopes around the active route's start disc and destination disc + pin. */
internal data class EndpointMarkerZones(
    val startBody: Rect? = null,
    val endBody: Rect? = null,
    val captionHalos: List<Rect> = emptyList(),
)

internal fun buildEndpointMarkerZones(
    route: StationRouter.Route?,
    model: Station3D.Model?,
    camera: StationCamera,
    stretch: Float,
    viewportWidthPx: Float,
    viewportHeightPx: Float,
    bodyPadPx: Float,
    haloPadPx: Float,
    viewProj: FloatArray = camera.viewProjection(viewportWidthPx, viewportHeightPx),
    scratch: FloatArray = FloatArray(3),
): EndpointMarkerZones {
    if (route == null || route.same || route.points.isEmpty() || viewportWidthPx <= 1f || viewportHeightPx <= 1f) {
        return EndpointMarkerZones()
    }
    fun projectEnvelope(pt: XYL, discRadiusM: Double, topHeightM: Double): Rect? {
        val baseZ = model?.z(pt.level) ?: 0.0
        var minX = Float.POSITIVE_INFINITY
        var minY = Float.POSITIVE_INFINITY
        var maxX = Float.NEGATIVE_INFINITY
        var maxY = Float.NEGATIVE_INFINITY
        // Sample the base, crown, disc rim and (for tall signs) crown rim.
        // Reuse the current frame's projection and scratch vector for both pins.
        val sampleCount = if (topHeightM >= 3.2) 10 else 6
        for (i in 0 until sampleCount) {
            val radius = if (i < 6) discRadiusM else 0.85
            val x =
                when (i) {
                    2,
                    6 -> pt.x - radius
                    3,
                    7 -> pt.x + radius
                    else -> pt.x
                }
            val y =
                when (i) {
                    0 -> baseZ
                    in 2..5 -> baseZ + 0.3
                    else -> baseZ + topHeightM
                }
            val z =
                when (i) {
                    4,
                    8 -> -pt.y + radius
                    5,
                    9 -> -pt.y - radius
                    else -> -pt.y
                }
            val p =
                StationCamera.project(
                    viewProj,
                    x.toFloat(),
                    (y * stretch).toFloat(),
                    z.toFloat(),
                    viewportWidthPx,
                    viewportHeightPx,
                    scratch,
                ) ?: continue
            if (p[2] > 1f) continue
            minX = min(minX, p[0])
            maxX = max(maxX, p[0])
            minY = min(minY, p[1])
            maxY = max(maxY, p[1])
        }
        if (!minX.isFinite()) return null
        if (maxX < -100f || minX > viewportWidthPx + 100f || maxY < -100f || minY > viewportHeightPx + 100f) return null
        return Rect(minX, minY, maxX, maxY)
    }

    fun inflate(r: Rect, pad: Float): Rect = Rect(r.left - pad, r.top - pad, r.right + pad, r.bottom + pad)

    val startRaw =
        if (camera.firstPerson) null else projectEnvelope(route.points.first(), discRadiusM = 1.1, topHeightM = 0.55)
    val endRaw =
        projectEnvelope(
            route.points.last(),
            discRadiusM = if (camera.firstPerson) 0.56 else 1.1,
            topHeightM = if (camera.firstPerson) 0.15 else 4.8,
        )
    return EndpointMarkerZones(
        startBody = startRaw?.let { inflate(it, bodyPadPx) },
        endBody = endRaw?.let { inflate(it, bodyPadPx) },
        captionHalos = listOfNotNull(startRaw, endRaw).map { inflate(it, haloPadPx) },
    )
}

internal fun labelClearsEndpointMarkers(
    label: DisplayLabel,
    rect: Rect,
    zones: EndpointMarkerZones,
): Boolean {
    when (label.endpointRole) {
        ENDPOINT_ROLE_END -> return zones.startBody?.overlaps(rect) != true
        ENDPOINT_ROLE_START -> return zones.endBody?.overlaps(rect) != true
    }
    if (isSelectedEndpointVisualKind(label.visualKind) || label.priority >= 85) return true
    if (zones.startBody?.overlaps(rect) == true || zones.endBody?.overlaps(rect) == true) return false
    if (label.priority < 45 && zones.captionHalos.any { it.overlaps(rect) }) return false
    return true
}

/**
 * Projects [label] into screen space and selects a non-overlapping [Rect] inside the viewport that clears UI
 * [obstacles], existing [taken] label boxes, and [markerZones]. Selected route endpoints fall back to mid/base/side
 * placements around their 3D marker when top or side chrome crowds the primary crown anchor.
 */
internal fun chooseLabelRect(
    label: DisplayLabel,
    viewProj: FloatArray,
    stretch: Float,
    labelWidthPx: Float,
    labelHeightPx: Float,
    viewportWidthPx: Float,
    viewportHeightPx: Float,
    edgePadPx: Float,
    gapPadPx: Float,
    markerGapPx: Float,
    obstacles: List<Rect>,
    taken: List<Rect>,
    markerZones: EndpointMarkerZones,
    projected: FloatArray? =
        StationCamera.project(
            viewProj,
            label.x.toFloat(),
            (label.y * stretch).toFloat(),
            label.z.toFloat(),
            viewportWidthPx,
            viewportHeightPx,
        ),
): Rect? {
    fun inFrustum(p: FloatArray?): Boolean =
        p != null &&
            p[2] <= 1f &&
            p[0] >= -50f &&
            p[0] <= viewportWidthPx + 50f &&
            p[1] >= -20f &&
            p[1] <= viewportHeightPx + 20f

    fun accepts(cand: Rect): Boolean {
        if (
            !labelFitsInViewport(cand, viewportWidthPx, viewportHeightPx, edgePadPx = edgePadPx, obstacles = obstacles)
        ) {
            return false
        }
        if (!labelClearsEndpointMarkers(label, cand, markerZones)) {
            return false
        }
        val padded = Rect(cand.left - gapPadPx, cand.top - gapPadPx, cand.right + gapPadPx, cand.bottom + gapPadPx)
        return taken.none { it.overlaps(padded) }
    }

    val halfWidth = labelWidthPx / 2f
    if (projected != null && inFrustum(projected)) {
        val x = projected[0]
        val y = projected[1]
        val primary = Rect(x - halfWidth, y - labelHeightPx, x + halfWidth, y)
        if (accepts(primary)) return primary
    }
    if (!isSelectedEndpointVisualKind(label.visualKind) || !label.baseY.isFinite()) return null

    // Try each alternate anchor only when the higher-priority one failed.
    val sideOffset = markerGapPx * 2f
    val fallback = FloatArray(3)
    for (base in 0..1) {
        val height = if (base == 0) 2.2 else 0.3
        val p =
            StationCamera.project(
                viewProj,
                label.x.toFloat(),
                ((label.baseY + height) * stretch).toFloat(),
                label.z.toFloat(),
                viewportWidthPx,
                viewportHeightPx,
                fallback,
            ) ?: continue
        if (!inFrustum(p)) continue
        val x = p[0]
        val y = p[1]
        val top = if (base == 0) y - labelHeightPx else y + markerGapPx
        val middle = Rect(x - halfWidth, top, x + halfWidth, top + labelHeightPx)
        if (accepts(middle)) return middle
        val sideTop = y - labelHeightPx / 2f
        val sideBottom = y + labelHeightPx / 2f
        val right = Rect(x + sideOffset, sideTop, x + sideOffset + labelWidthPx, sideBottom)
        if (accepts(right)) return right
        val left = Rect(x - sideOffset - labelWidthPx, sideTop, x - sideOffset, sideBottom)
        if (accepts(left)) return left
    }
    return null
}

internal data class FloorChangeChipData(
    val kind: StationRouter.StepKind,
    val dir: String?,
    val toLevel: Double,
    val toLevelTag: String,
)

internal fun routeFloorChanges(route: StationRouter.Route): List<FloorChangeChipData> =
    route.steps.zip(route.markers).mapNotNull { (s, m) ->
        if (m.changes) FloorChangeChipData(s.kind, s.dir, s.toLevel, formatLevelTag(m.toNumber)) else null
    }

internal fun formatFloorChangeSummary(
    count: Int,
    language: String,
    allOnOneFloorText: String,
): String {
    if (count <= 0) return allOnOneFloorText
    val lang = language.lowercase().substringBefore('-').substringBefore('_')
    return when (lang) {
        "de" -> "$count Ebenenwechsel"
        "fr" -> if (count == 1) "1 changement d'étage" else "$count changements d'étage"
        "it" -> if (count == 1) "1 cambio di piano" else "$count cambi di piano"
        else -> if (count == 1) "1 change of floor" else "$count changes of floor"
    }
}

/**
 * True when the guidance/overlay card should dock as a side panel at BottomStart instead of spanning the bottom:
 * - landscape phones (including compact displays / large display scale): width >= 480dp and width > height * 1.15f;
 * - desk, tablet, and unfolded inner screens: width >= 640dp.
 */
internal fun isHorizontalStationLayout(viewportWidthDp: Float, viewportHeightDp: Float): Boolean =
    (viewportWidthDp >= 480f && viewportWidthDp > viewportHeightDp * 1.15f) || viewportWidthDp >= 640f

/** Responsive max height (in dp) of the guidance sheet across portrait, landscape phones, and desk/tablet detents. */
internal fun computeSheetMaxHeightDp(
    viewportHeightDp: Float,
    topReservedDp: Float,
    snap: StationSheetSnap,
    isHorizontal: Boolean,
): Float {
    val ceiling = (viewportHeightDp - topReservedDp).coerceAtLeast(136f)
    if (isHorizontal) {
        val desk = viewportHeightDp >= 600f
        return when (snap) {
            StationSheetSnap.PEEK ->
                min(
                    ceiling,
                    if (desk) min(260f, max(viewportHeightDp * 0.32f, 168f)) else max(viewportHeightDp * 0.44f, 148f),
                )
            StationSheetSnap.HALF ->
                min(
                    ceiling,
                    if (desk) min(520f, max(viewportHeightDp * 0.62f, 260f)) else max(viewportHeightDp * 0.72f, 210f),
                )
            StationSheetSnap.FULL -> ceiling
        }
    }
    return when (snap) {
        StationSheetSnap.PEEK -> min(ceiling, max(viewportHeightDp * 0.30f, 184f))
        StationSheetSnap.HALF -> min(ceiling, max(viewportHeightDp * 0.48f, 276f))
        StationSheetSnap.FULL -> min(ceiling, max(viewportHeightDp * 0.84f, 320f))
    }
}

/**
 * Fraction of the viewport height reserved at the bottom when framing the 3D camera, mirroring `view.setInsets` in
 * `apps/web/src/station-view.ts` (`Math.min(bottom, R.height * 0.5)`). Side-docked horizontal sheets leave the right
 * canvas open.
 */
internal fun computeCameraBottomShare(
    viewportWidthPx: Float,
    viewportHeightPx: Float,
    bottomOverlayRect: Rect?,
    isHorizontal: Boolean,
): Double {
    if (bottomOverlayRect == null || bottomOverlayRect.isEmpty || viewportHeightPx <= 1f) return 0.0
    if (isHorizontal && bottomOverlayRect.width < viewportWidthPx * 0.62f) return 0.08
    val coveredBottom = (viewportHeightPx - bottomOverlayRect.top).coerceAtLeast(0f)
    return (coveredBottom / viewportHeightPx).toDouble().coerceIn(0.0, 0.55)
}

/**
 * Computes the unobstructed 3D viewport shares ([StationViewportInsets]) below floating top headers/cues and above (or
 * beside, on landscape/desk screens) the foreground guidance/coach/platform card and right-hand rail.
 */
internal fun computeCameraViewportInsets(
    viewportWidthPx: Float,
    viewportHeightPx: Float,
    topStartRect: Rect?,
    topEndRect: Rect?,
    rightRailRect: Rect?,
    bottomCardRect: Rect?,
    isHorizontal: Boolean,
    statusBarTopPx: Float = 0f,
    navBarBottomPx: Float = 0f,
): StationViewportInsets {
    if (viewportWidthPx <= 1f || viewportHeightPx <= 1f) return StationViewportInsets.NONE
    val ts = topStartRect?.takeIf { !it.isEmpty }
    val te = topEndRect?.takeIf { !it.isEmpty }
    val rr = rightRailRect?.takeIf { !it.isEmpty }
    val bc = bottomCardRect?.takeIf { !it.isEmpty }

    // Candidate A: vertical band below top overlays and above bottom sheet/card, clear of right controls rail
    val topA = max(statusBarTopPx, max(ts?.bottom ?: 0f, te?.bottom ?: 0f)).coerceIn(0f, viewportHeightPx * 0.45f)
    val botA =
        (if (bc != null) max(navBarBottomPx, viewportHeightPx - bc.top) else navBarBottomPx).coerceIn(
            0f,
            viewportHeightPx * 0.65f,
        )
    val bandBottomY = viewportHeightPx - botA
    val rightA =
        if (rr != null && rr.bottom > topA + 8f && rr.top < bandBottomY - 8f) {
            (viewportWidthPx - rr.left).coerceIn(0f, viewportWidthPx * 0.22f)
        } else 0f
    val widthA = (viewportWidthPx - rightA).coerceAtLeast(0f)
    val heightA = (viewportHeightPx - topA - botA).coerceAtLeast(0f)
    val areaA = widthA * heightA

    // Candidate B: open right pane beside a side-docked card (landscape phones, tablets, desktop windows)
    val sideDocked =
        bc != null && (isHorizontal || bc.right < viewportWidthPx * 0.68f) && bc.right < viewportWidthPx * 0.72f
    if (sideDocked) {
        val leftHeaderRight =
            if (ts != null && ts.right <= viewportWidthPx * 0.62f && ts.bottom > viewportHeightPx * 0.28f) ts.right
            else 0f
        val leftB = max(bc.right, leftHeaderRight).coerceIn(0f, viewportWidthPx * 0.65f)
        val rightB = if (rr != null) (viewportWidthPx - rr.left).coerceIn(0f, viewportWidthPx * 0.22f) else 0f
        val topB =
            max(
                    statusBarTopPx,
                    if (ts != null && ts.right > leftB + 12f) ts.bottom else 0f,
                )
                .coerceIn(0f, viewportHeightPx * 0.35f)
        val botB = navBarBottomPx.coerceIn(0f, viewportHeightPx * 0.20f)
        val widthB = (viewportWidthPx - leftB - rightB).coerceAtLeast(0f)
        val heightB = (viewportHeightPx - topB - botB).coerceAtLeast(0f)
        if (widthB * heightB > areaA) {
            return StationViewportInsets(
                    topShare = (topB / viewportHeightPx).toDouble(),
                    bottomShare = (botB / viewportHeightPx).toDouble(),
                    leftShare = (leftB / viewportWidthPx).toDouble(),
                    rightShare = (rightB / viewportWidthPx).toDouble(),
                )
                .sanitized()
        }
    }

    return StationViewportInsets(
            topShare = (topA / viewportHeightPx).toDouble(),
            bottomShare = (botA / viewportHeightPx).toDouble(),
            leftShare = 0.0,
            rightShare = (rightA / viewportWidthPx).toDouble(),
        )
        .sanitized()
}

/**
 * Frame-0 offline fallback for station UI keys sourced from `shared/i18n/{de,fr,it}.json`, so station controls never
 * flash English while bundled JSON assets are still loading on IO (or in isolated JVM Compose UI tests).
 */
private val STATION_WEB_STRINGS: Map<String, Triple<String, String, String>> =
    mapOf(
        "Start" to Triple("Start", "Départ", "Partenza"),
        "Next" to Triple("Weiter", "Suivant", "Avanti"),
        "Previous step" to Triple("Vorheriger Schritt", "Étape précédente", "Passo precedente"),
        "All steps" to Triple("Alle Schritte", "Toutes les étapes", "Tutti i passi"),
        "Hide all steps" to Triple("Alle Schritte ausblenden", "Masquer toutes les étapes", "Nascondi tutti i passi"),
        "all on one floor" to Triple("alles auf einer Ebene", "tout sur un seul étage", "tutto sullo stesso piano"),
        "The way to {1}" to Triple("Der Weg nach {1}", "Le chemin vers {1}", "Il percorso verso {1}"),
        "You are already there." to Triple("Sie sind schon da.", "Vous y êtes déjà.", "Sei già arrivato."),
        "Escalator" to Triple("Rolltreppe", "Escalator", "Scala mobile"),
        "Stairs" to Triple("Treppe", "Escalier", "Scale"),
        "Lift" to Triple("Lift", "Ascenseur", "Ascensore"),
        "Ramp" to Triple("Rampe", "Rampe", "Rampa"),
        "Level {1}" to Triple("Ebene {1}", "Niveau {1}", "Livello {1}"),
        "Platform {1}" to Triple("Gleis {1}", "Voie {1}", "Binario {1}"),
        "Pier {1}" to Triple("Steg {1}", "Débarcadère {1}", "Pontile {1}"),
        "Bay {1}" to Triple("Kante {1}", "Quai {1}", "Corsia {1}"),
        "· sector {1}" to Triple("· Sektor {1}", "· secteur {1}", "· settore {1}"),
        "Step-free" to Triple("Stufenlos", "Sans marches", "Senza gradini"),
        "Close" to Triple("Schliessen", "Fermer", "Chiudi"),
        "Close the 3D view" to Triple("3D-Ansicht schliessen", "Fermer la vue 3D", "Chiudi la vista 3D"),
        "Show more of the card" to
            Triple("Mehr Infos zeigen", "Afficher plus de la fiche", "Mostra di più della scheda"),
        "Show less of the card" to
            Triple("Weniger Infos zeigen", "Afficher moins de la fiche", "Mostra meno della scheda"),
        "Show the whole station" to
            Triple("Den ganzen Bahnhof zeigen", "Afficher toute la gare", "Mostra tutta la stazione"),
        "The whole way" to Triple("Der ganze Weg", "Tout le chemin", "Tutto il percorso"),
        "The whole station" to Triple("Der ganze Bahnhof", "Toute la gare", "Tutta la stazione"),
        "Then:" to Triple("Danach:", "Puis :", "Poi:"),
        "Start here" to Triple("Hier starten", "Départ ici", "Partenza da qui"),
        "Go here" to Triple("Hierhin", "Aller ici", "Vai qui"),
        "Clear" to Triple("Löschen", "Effacer", "Cancella"),
        "Change" to Triple("Ändern", "Modifier", "Modifica"),
        "From" to Triple("Von", "De", "Da"),
        "To" to Triple("Nach", "À", "A"),
        "Sector" to Triple("Sektor", "Secteur", "Settore"),
        "Play the way through" to Triple("Weg abspielen", "Lire le parcours", "Riproduci il percorso"),
        "Pause the play-through" to
            Triple("Wiedergabe pausieren", "Mettre le parcours en pause", "Metti in pausa la riproduzione"),
        "Walk it in first person" to
            Triple("In der Ich-Perspektive gehen", "Parcourir à la première personne", "Percorrilo in prima persona"),
        "Leave first person" to
            Triple("Ich-Perspektive verlassen", "Quitter la première personne", "Esci dalla prima persona"),
        "Coach {1}" to Triple("Wagen {1}", "Voiture {1}", "Carrozza {1}"),
        "Coach" to Triple("Wagen", "Voiture", "Carrozza"),
        "Class {1}" to Triple("{1}. Klasse", "Classe {1}", "Classe {1}"),
        "Closed" to Triple("Geschlossen", "Fermé", "Chiuso"),
        "Station" to Triple("Bahnhof", "Gare", "Stazione"),
        "Loading the station…" to
            Triple("Bahnhof wird geladen…", "Chargement de la gare…", "Caricamento della stazione…"),
        "3D view of" to Triple("3D-Ansicht von", "Vue 3D de", "Vista 3D di"),
        "Drag to turn, pinch to zoom" to
            Triple(
                "Ziehen zum Drehen, mit zwei Fingern zoomen",
                "Glisser pour tourner, pincer pour zoomer",
                "Trascinare per ruotare, pizzicare per ingrandire",
            ),
        "Turn left" to Triple("Links abbiegen", "Tourner à gauche", "Svoltare a sinistra"),
        "Turn right" to Triple("Rechts abbiegen", "Tourner à droite", "Svoltare a destra"),
        "Bear left" to Triple("Leicht links halten", "Légèrement à gauche", "Tenere la sinistra"),
        "Bear right" to Triple("Leicht rechts halten", "Légèrement à droite", "Tenere la destra"),
        "Turn around" to Triple("Umkehren", "Faire demi-tour", "Fare inversione"),
        "There is no 3D view of this station." to
            Triple(
                "Für diesen Bahnhof gibt es keine 3D-Ansicht.",
                "Il n’y a pas de vue 3D pour cette gare.",
                "Nessuna vista 3D per questa stazione.",
            ),
        "The 3D view could not be loaded." to
            Triple(
                "Die 3D-Ansicht konnte nicht geladen werden.",
                "La vue 3D n’a pas pu être chargée.",
                "Impossibile caricare la vista 3D.",
            ),
        "The 3D view could not be shown" to
            Triple(
                "Die 3D-Ansicht konnte nicht angezeigt werden",
                "La vue 3D n’a pas pu être affichée",
                "Impossibile mostrare la vista 3D",
            ),
        "No way found inside the station for this walk." to
            Triple(
                "Für diesen Fussweg wurde im Bahnhof kein Weg gefunden.",
                "Aucun chemin trouvé dans la gare pour ce parcours.",
                "Nessun percorso trovato nella stazione per questo tragitto.",
            ),
        "Destination" to Triple("Ziel", "Destination", "Destinazione"),
        "Tickets" to Triple("Billette", "Billets", "Biglietti"),
        "Toilets" to Triple("Toiletten", "Toilettes", "Servizi igienici"),
        "Information" to Triple("Information", "Informations", "Informazioni"),
        "Meeting point" to Triple("Treffpunkt", "Point de rencontre", "Punto d’incontro"),
        "Lockers" to Triple("Schliessfächer", "Consignes", "Armadietti"),
        "Entrance" to Triple("Eingang", "Entrée", "Ingresso"),
        "Your location" to Triple("Dein Standort", "Votre position", "La tua posizione"),
        "Where you are" to Triple("Hier bist du", "Vous êtes ici", "Sei qui"),
        "Dropped pin" to Triple("Gesetzte Markierung", "Repère placé", "Segnaposto"),
        "Map centre" to Triple("Kartenmitte", "Centre de la carte", "Centro mappa"),
        "Schematic walls" to Triple("Schematische Wände", "Murs schématiques", "Pareti schematiche"),
        "Show details" to Triple("Details anzeigen", "Afficher les détails", "Mostra dettagli"),
        "Hide details" to Triple("Details ausblenden", "Masquer les détails", "Nascondi dettagli"),
        "First person: heights from the model; walls and rooms are schematic." to
            Triple(
                "Ego-Perspektive: Höhen aus dem Modell; Wände und Räume sind schematisch.",
                "Première personne : hauteurs issues du modèle ; murs et pièces schématiques.",
                "Prima persona: altezze dal modello; pareti e locali sono schematici.",
            ),
    )

/** What a facility of the shared viewer is called; one that is not known by the words of its kind. */
private fun facilityName(kind: String): String =
    when (kind) {
        "tickets" -> "Tickets"
        "toilets" -> "Toilets"
        "info" -> "Information"
        "meeting-point" -> "Meeting point"
        "lockers" -> "Lockers"
        else -> kind.replace('-', ' ').replaceFirstChar { it.uppercase() }
    }

internal fun translateStationUiString(english: String, language: String): String {
    val lang = language.lowercase().substringBefore('-').substringBefore('_')
    if (lang != "de" && lang != "fr" && lang != "it") return english
    val row = STATION_WEB_STRINGS[english] ?: return english
    return when (lang) {
        "de" -> row.first
        "fr" -> row.second
        else -> row.third
    }
}

@Composable
internal fun trStation(english: String): String {
    val resolved = tr(english)
    if (resolved != english) return resolved
    return translateStationUiString(english, currentTranslationSnapshot().language)
}
