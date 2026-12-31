package app.omniroute.santiago.stations

import androidx.compose.runtime.Composable
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import app.omniroute.santiago.indoor.IndoorSession
import app.omniroute.santiago.kante.IdentityWire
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
internal fun List<Station3D.Level>.tag(level: Double): String = formatLevelTag(numbers(listOf(level)).single())

internal fun List<Station3D.Level>.numbers(levels: List<Double>): List<Double> =
    StationIdentity.floorNumbers(map { IdentityWire.Floor(id = it.id, number = it.number) }, levels)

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

/**
 * A name in the words and looks of the app. What it is called at the shared viewer ([kind]) decides how it is placed.
 */
internal data class DisplayLabel(
    val rawText: String,
    val displayText: String,
    val visualKind: String,
    val x: Double,
    val y: Double,
    val z: Double,
    val level: Double,
    val kind: String,
    /** The traveller's own platform, coach or entrance. */
    val chosen: Boolean = false,
    val priority: Int = 0,
    val near: Double = 0.0,
    val aside: Boolean = false,
    /** The closed room it is in, whose own walls do not hide it (-1: none). */
    val room: Int = -1,
) {
    val shownText = if (displayText.length > 36) displayText.take(35).trimEnd() + "…" else displayText
    val layoutKey = "$visualKind|$shownText"
    /** It names an end of the way at its mark. */
    val isEnd: Boolean
        get() = kind == "start" || kind == "end"
}

private data class EndpointAnchor(
    val x: Double,
    val y: Double,
    val z: Double,
    val level: Double,
)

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
                if (xy != null) return EndpointAnchor(xy.x, bz + 2.2, -xy.y, lv)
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
            xy?.let { EndpointAnchor(it.x, bz + 2.2, -it.y, lv) }
        }
        is StationPoint.Entrance -> {
            if (hasMatchingSceneLabel) return null
            val en = model.entrances.firstOrNull { it.name.equals(point.name, ignoreCase = true) } ?: return null
            val bz = model.z(en.level)
            EndpointAnchor(en.xy.x, bz + 3.2, -en.xy.y, en.level)
        }
        is StationPoint.Coordinate -> {
            val xy = model.toLocal(point.latitude, point.longitude)
            if (hypot(xy.x, xy.y) > 1200.0) return null
            val lv = point.level ?: 0.0
            val bz = model.z(lv)
            EndpointAnchor(xy.x, bz + 2.2, -xy.y, lv)
        }
    }
}

/**
 * The names over the station in the traveller's language and in the looks of the app. Both ends of the way are named at
 * their marks, and the signs of the same platform or entrance are left out then. Which names are shown, and where, is
 * up to the shared viewer ([StationLabels]).
 */
internal fun prepareDisplayLabels(
    sceneLabels: List<SceneLabel>,
    trainLabels: List<SceneLabel>,
    model: Station3D.Model?,
    route: StationRouter.Route?,
    from: StationPoint?,
    to: StationPoint?,
    frameWhole: Boolean,
    pov: Boolean,
    language: String,
): List<DisplayLabel> {
    val levels = model?.levels.orEmpty()
    val trainKeys = model?.platformRefs.orEmpty().map { StationRouter.platformKey(it) }.filter { it.isNotEmpty() }
    val hasWay = route != null && !route.same && route.points.isNotEmpty()
    val hasTrainSectors = trainLabels.any { it.kind == "sector" }

    /** One end of the walk: what the signs call it, and what it is called at its mark. */
    class End(val point: StationPoint?, stop: Station3D.Stop?, val isDestination: Boolean) {
        val ref = ((point as? StationPoint.Platform)?.ref ?: stop?.ref)?.takeIf { it.isNotBlank() }
        val key = ref?.let { StationRouter.platformKey(it) }?.takeIf { it.isNotEmpty() }
        val entrance = (point as? StationPoint.Entrance)?.name?.takeIf { it.isNotBlank() }
        val platformText = ref?.let {
            val stops = model?.stops.orEmpty().filter { s -> StationRouter.platformKey(s.ref) == key }
            val mode = stop?.mode ?: (stops.firstOrNull { s -> s.isTrain } ?: stops.firstOrNull())?.mode
            formatEndpointPlatformLabel(
                rawRef = it,
                sector = (point as? StationPoint.Platform)?.sector,
                stopMode = mode,
                isTrainPlatform =
                    when {
                        mode != null -> mode == "train"
                        trainKeys.isNotEmpty() -> key in trainKeys
                        else -> key.orEmpty().any { c -> c.isDigit() }
                    },
                includeSector = !hasTrainSectors,
                language = language,
            )
        }

        fun isNamedBy(l: SceneLabel) =
            when (l.kind) {
                "platform" -> key != null && key in StationIdentity.signKeys(l.text)
                "entrance" -> entrance != null && l.text.equals(entrance, ignoreCase = true)
                else -> false
            }

        val anchor: EndpointAnchor? =
            when {
                frameWhole -> null
                route != null && hasWay -> {
                    val p = if (isDestination) route.points.last() else route.points.first()
                    val up = if (pov) 2.2 else if (isDestination) 4.95 else 1.35
                    EndpointAnchor(p.x, (model?.z(p.level) ?: 0.0) + up, -p.y, p.level)
                }
                route == null && (isDestination || to == null) ->
                    singlePointAnchor(model, point, hasMatchingSceneLabel = sceneLabels.any { isNamedBy(it) })
                else -> null
            }

        fun label(): DisplayLabel? {
            val at = anchor ?: return null
            val (text, look) =
                when {
                    platformText != null -> platformText to "platform-selected"
                    entrance != null ->
                        (translateStationEntranceName(entrance, language) ?: entrance) to "entrance-selected"
                    point is StationPoint.Coordinate ->
                        formatCoordinateEndpointLabel(point, isDestination, language) to
                            if (isDestination) "endpoint-end" else "endpoint-start"
                    else -> return null
                }
            val kind = if (isDestination) "end" else "start"
            return DisplayLabel(ref ?: entrance ?: text, text, look, at.x, at.y, at.z, at.level, kind)
        }
    }

    val ends = listOf(End(to, route?.toStop, isDestination = true), End(from, route?.fromStop, isDestination = false))
    val out = ArrayList<DisplayLabel>(sceneLabels.size + trainLabels.size + 2)
    ends.mapNotNullTo(out) { it.label() }
    for (l in sceneLabels + trainLabels) {
        if (l.text.isBlank() && l.kind != "level") continue
        val end = ends.firstOrNull { it.isNamedBy(l) }
        if (end?.anchor != null) continue
        fun add(text: String, look: String, kind: String = l.kind, chosen: Boolean = false) {
            out.add(
                DisplayLabel(
                    rawText = l.text,
                    displayText = text,
                    visualKind = look,
                    x = l.x,
                    y = l.y,
                    z = l.z,
                    level = l.level,
                    kind = kind,
                    chosen = chosen,
                    priority = l.priority,
                    near = l.near,
                    aside = l.aside,
                    room = l.room,
                ),
            )
        }
        when (l.kind) {
            "coach-selected" -> add(l.text, l.kind, kind = "picked")
            "coach-pick" -> add(l.text, l.kind, kind = "coach", chosen = true)
            "sector" -> add(l.text, l.kind, chosen = true)
            "platform-sector" -> add(l.text, "sector", kind = "sector")
            "platform" -> {
                val keys = StationIdentity.signKeys(l.text)
                val isTrain =
                    if (trainKeys.isNotEmpty()) keys.any { it in trainKeys }
                    else keys.any { key -> key.any { it.isDigit() } }
                when {
                    end != null ->
                        add(end.platformText.takeIf { !frameWhole } ?: l.text, "platform-selected", chosen = true)
                    else -> add(l.text, if (isTrain) "platform" else "bay")
                }
            }
            "level" ->
                add(
                    levels.firstOrNull { it.id == l.level }?.let { formatFloorSlabLabel(it, language) } ?: l.text,
                    l.kind,
                )
            "entrance" ->
                add(
                    translateStationEntranceName(l.text, language) ?: l.text,
                    if (end != null) "entrance-selected" else l.kind,
                    chosen = end != null,
                )
            "facility" -> add(translateStationUiString(facilityName(l.text), language), "place")
            "place" -> add(translateStationLevelName(l.text, language) ?: l.text, l.kind)
            "coach" -> add(l.text, l.kind)
            // Shops, rooms and buildings keep their proper names.
            else -> add(l.text, "room")
        }
    }
    return out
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
